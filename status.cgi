#!/usr/bin/env perl

require './zfsmanager-lib.pl';
ReadParse();

sub parse_scrub_scan_metrics
{
my ($scan_lines) = @_;
my @lines = ref($scan_lines) eq 'ARRAY'
	? grep { defined($_) && $_ ne '' } @$scan_lines
	: ();

my %scan = (
	raw_lines => \@lines,
	summary => '',
	time => '',
	time_label => '',
	scanned => '',
	scan_rate => '',
	issued => '',
	issue_rate => '',
	repaired => '',
	progress_pct => '',
	progress_num => undef,
	eta => '',
	eta_is_duration => 0,
	in_progress => 0,
);

return \%scan unless @lines;

my $headline = $lines[0];
if ($headline =~ /^(.*)\s+since\s+(.+?)\s*$/i) {
	$scan{summary} = $1;
	$scan{time} = $2;
	$scan{time_label} = 'Started';
} elsif ($headline =~ /^(.*)\s+on\s+(.+?)\s*$/i) {
	$scan{summary} = $1;
	$scan{time} = $2;
	$scan{time_label} = 'Completed';
} else {
	$scan{summary} = $headline;
}

$scan{in_progress} = ($scan{summary} =~ /scrub in progress/i) ? 1 : 0;

if (@lines > 1) {
	my $line2 = $lines[1];
	if ($line2 =~ /^(.+?)\s+scanned(?:\s+at\s+([^,]+))?,\s+(.+?)\s+issued(?:\s+at\s+(.+?))?\s*$/i) {
		$scan{scanned} = $1;
		$scan{scan_rate} = $2 if defined $2;
		$scan{issued} = $3 if defined $3;
		$scan{issue_rate} = $4 if defined $4;
	} elsif ($line2 =~ /^(.+?)\s+scanned(?:\s+at\s+(.+?))?\s*$/i) {
		$scan{scanned} = $1;
		$scan{scan_rate} = $2 if defined $2;
	}
}

if (@lines > 2) {
	if ($lines[2] =~ /^(.+?)\s+repaired,\s+([0-9]+(?:\.[0-9]+)?)%\s+done,\s+(.+?)\s+to go\s*$/i) {
		$scan{repaired} = $1;
		$scan{progress_pct} = $2 . '%';
		$scan{progress_num} = $2 + 0;
		$scan{eta} = $3;
		$scan{eta_is_duration} = 1;
	} elsif ($lines[2] =~ /^(.+?)\s+repaired,\s+([0-9]+(?:\.[0-9]+)?)%\s+done,\s+(.+?)\s*$/i) {
		$scan{repaired} = $1;
		$scan{progress_pct} = $2 . '%';
		$scan{progress_num} = $2 + 0;
		$scan{eta} = $3;
		$scan{eta_is_duration} = 0;
	} elsif ($lines[2] =~ /^(.+?)\s+repaired,\s+([0-9]+(?:\.[0-9]+)?)%\s+done\s*$/i) {
		$scan{repaired} = $1;
		$scan{progress_pct} = $2 . '%';
		$scan{progress_num} = $2 + 0;
	} elsif ($lines[2] =~ /^(.+?)\s+repaired(?:,|\s*$)/i) {
		$scan{repaired} = $1;
	}
}

for my $key (qw(summary time scanned scan_rate issued issue_rate repaired progress_pct eta)) {
	$scan{$key} = '' unless defined $scan{$key};
	$scan{$key} =~ s/\s+/ /g;
	$scan{$key} =~ s/^\s+|\s+$//g;
}

return \%scan;
}

sub get_pool_scan_details
{
my ($cmd) = @_;
my @scan_lines = ();
my $in_scan = 0;

foreach my $line (split(/\n/, $cmd)) {
	chomp($line);
	if ($line =~ /^\s*scan:\s*(.*?)\s*$/) {
		push @scan_lines, $1 if defined($1) && $1 ne '';
		$in_scan = 1;
		next;
	}
	next unless $in_scan;
	last if ($line =~ /^\s*(?:pool|state|status|action|see|scan|config|errors):/i);
	if ($line =~ /^\s+(.*?)\s*$/) {
		my $cont = $1;
		if (defined($cont) && $cont ne '') {
			push @scan_lines, $cont;
			next;
		}
	}
	last if ($line !~ /^\s*$/);
}

return parse_scrub_scan_metrics(\@scan_lines);
}

my $can_pool_props = $config{'pool_properties'} eq '1' && has_acl_permission('upool_properties');
my $can_pool_destroy = $config{'pool_destroy'} eq '1' && has_acl_permission('upool_destroy');
my $can_zfs_props = $config{'zfs_properties'} eq '1' && has_acl_permission('uzfs_properties');
my $can_zfs_destroy = $config{'zfs_destroy'} eq '1' && has_acl_permission('uzfs_destroy');
my $can_snap_destroy = $config{'snap_destroy'} eq '1' && has_acl_permission('usnap_destroy');

#show pool status
if ($in{'pool'})
{
if ($in{'pool'} !~ /^[a-zA-Z0-9\.\-\_]+$/) { error($text{'error_invalid_pool'} || "Invalid pool name"); }
ui_print_header(undef, $text{'status_title'}, "", undef, 1, 1);

#Show pool information
my $output = pool_status_output($in{'pool'});
my %datasets = list_zfs("-r ".$in{'pool'});
ui_zpool_list($in{'pool'}, undef, $output, \%datasets);

#show properties for pool
my $pool_properties = ui_zpool_properties($in{'pool'});

#Show associated file systems

ui_zfs_list(undef, undef, undef, \%datasets);

#Show device configuration
#TODO: show devices by vdev hierarchy
my %status = zpool_status($in{'pool'}, $output);
my $scan = get_pool_scan_details($output);
my $has_device_rows = scalar(keys %status) > 1;
if ($has_device_rows) {
my %smart_cache;
print ui_columns_start([ "Device Name", "Device Path", "Label", "State", "Read", "Write", "Cksum", "Model", "Serial", "Temp", "SMART", "Action" ]);
foreach $key (sort {$a <=> $b} (keys %status))
{
	next if $key == 0;
	my ($model, $serial, $temp, undef, $label, $disk) = get_disk_details($status{$key}{name}, \%smart_cache);
	my $smart = get_smart_status($disk, \%smart_cache);
	my $action = "";
	if ($can_pool_props && $status{$key}{state} !~ /^(?:ONLINE|AVAIL|INUSE)$/ && !is_vdev_group($status{$key}{name})) {
		$action = ui_post_action_link('Replace Disk', 'cmd.cgi',
			{ 'cmd' => 'replace', 'pool' => $status{0}{pool}, 'vdev' => $status{$key}{name}, 'xnavigation' => 1 },
			"Are you sure you want to replace disk ".$status{$key}{name}."?");
	}
	my $prefix = $status{$key}{parent} eq 'pool' ? '' : '|_';
	my $link = "<a href='config-vdev.cgi?pool=".u($status{0}{pool})."&dev=$key&expected=".u($status{$key}{name})."&xnavigation=1'>".$prefix.h($status{$key}{name})."</a>";
	my $temperature = $disk eq '-' ? '-' : ui_disk_temperature($temp);
	print ui_columns_row([$link, h($disk), h($label), h($status{$key}{state}), h($status{$key}{read}), h($status{$key}{write}), h($status{$key}{cksum}), h($model), h($serial), $temperature, $smart, $action]);
	
}
print ui_columns_end();
my ($warn, $crit) = smart_limits();
print "<small>SMART temperature thresholds &mdash; Warning $warn &deg;C / Critical $crit &deg;C</small>";
}
print ui_table_start("Status", "width=100%", 2, [ { 'width' => '15%' }, { 'width' => '85%' } ]);
my $scan_summary = $scan->{summary} || $status{0}{scan} || '';
my $show_pool_io_counters = !$has_device_rows ||
	($status{0}{read} && $status{0}{read} ne '0') ||
	($status{0}{write} && $status{0}{write} ne '0') ||
	($status{0}{cksum} && $status{0}{cksum} ne '0');
print ui_table_row("<b>Scan:</b>", h($scan_summary));
if ($scan->{in_progress}) {
	print ui_table_row("<b>Started:</b>", h($scan->{time})) if $scan->{time};
	print ui_table_row("<b>Progress:</b>", h($scan->{progress_pct})) if $scan->{progress_pct};
	print ui_table_row("<b>Scanned:</b>", h($scan->{scanned}.($scan->{scan_rate} ? " at ".$scan->{scan_rate} : '')))
		if ($scan->{scanned} || $scan->{scan_rate});
	print ui_table_row("<b>Issued:</b>", h($scan->{issued}.($scan->{issue_rate} ? " at ".$scan->{issue_rate} : '')))
		if ($scan->{issued} || $scan->{issue_rate});
	print ui_table_row("<b>Repaired:</b>", h($scan->{repaired})) if $scan->{repaired};
	if ($scan->{eta}) {
		my $eta_text = $scan->{eta};
		$eta_text .= " to go" if $scan->{eta_is_duration};
		print ui_table_row("<b>ETA:</b>", h($eta_text));
	}
	if (@{$scan->{raw_lines}} > 1 && !$scan->{scanned} && !$scan->{issued} && !$scan->{repaired} && !$scan->{eta}) {
		my @extra_scan_lines = @{$scan->{raw_lines}};
		shift @extra_scan_lines;
		my $scan_details = join("<br />", map { h($_) } @extra_scan_lines);
		print ui_table_row("<b>Scan details:</b>", $scan_details) if $scan_details ne '';
	}
}
if ($show_pool_io_counters) {
	print ui_table_row("<b>Read:</b>", h($status{0}{read}));
	print ui_table_row("<b>Write:</b>", h($status{0}{write}));
	print ui_table_row("<b>Checksum:</b>", h($status{0}{cksum}));
}
print ui_table_row("<b>Errors:</b>", h($status{0}{errors}));
print ui_table_end();

if ($status{0}{status} or $status{0}{action} or $status{0}{see}) {
	print ui_table_start("Attention", "width=100%", "10");
	if ($status{0}{status}) { print ui_table_row("Status:", h($status{0}{status})); }
	if ($status{0}{action}) { print ui_table_row("Action:", h($status{0}{action})); }
	if ($status{0}{see}) { print ui_table_row("See:", h($status{0}{see})); }
	print ui_table_end();
}
	

#--tasks table--
print ui_table_start("Tasks", "width=100%", "10", ['align=left'] );
my $pool_task_rows = 0;
if ($can_zfs_props) {
	print ui_table_row("New file system: ", "<a href='create.cgi?create=zfs&parent=".u($in{pool})."&xnavigation=1'>Create file system</a>");
	$pool_task_rows++;
}
if ($can_pool_props) {
	if ($status{0}{scan} =~ /scrub in progress/) {
		print ui_table_row('Scrub ', ui_post_action_link('Stop scrub', 'cmd.cgi',
			{ 'cmd' => 'scrub', 'stop' => 'y', 'pool' => $in{pool}, 'xnavigation' => 1 }));
	} else {
		print ui_table_row('Scrub ', ui_post_action_link('Scrub pool', 'cmd.cgi',
			{ 'cmd' => 'scrub', 'pool' => $in{pool}, 'xnavigation' => 1 },
			"Are you sure you want to scrub pool ".$in{pool}."?"));
	}
	$pool_task_rows++;
	my $upgrade = pool_upgrade_info($in{'pool'}, $pool_properties, $status{0});
	my $upgrade_row = h($upgrade->{message});
	if ($upgrade->{available}) {
		$upgrade_row .= ' &nbsp; '.ui_post_action_link('Upgrade pool', 'cmd.cgi',
			{ 'cmd' => 'upgrade', 'pool' => $in{pool}, 'xnavigation' => 1 });
	}
	print ui_table_row('Upgrade ', $upgrade_row);
	$pool_task_rows++;
	print ui_table_row('Export ', ui_post_action_link('Export pool', 'cmd.cgi',
		{ 'cmd' => 'export', 'pool' => $in{pool}, 'xnavigation' => 1 }));
	$pool_task_rows++;
}
if ($can_pool_destroy) {
	print ui_table_row("Destroy ", "<a href='create.cgi?destroy_pool=".u($in{pool})."&xnavigation=1'>Destroy this pool</a>");
	$pool_task_rows++;
}
if (!$pool_task_rows) {
	print ui_table_row("Info", "No actions available for your ACL.");
}
print ui_table_end();

ui_print_footer('index.cgi?xnavigation=1', $text{'index_return'});
}

#show filesystem status
if ($in{'zfs'})
{
	if (!is_valid_zfs_name($in{'zfs'})) { error($text{'error_invalid_zfs'} || "Invalid filesystem name"); }
	ui_print_header(undef, "ZFS File System", "", undef, 1, 1);
	#start status tab
	my %children = list_zfs("-d1 ".$in{'zfs'});
	my %current;
	$current{$in{'zfs'}} = delete $children{$in{'zfs'}} if exists $children{$in{'zfs'}};
	ui_zfs_list(undef, undef, undef, \%current);

	#show properties for filesystem
	my %hash = ui_zfs_properties($in{'zfs'});

	#show child filesystems
	print "<h4>$text{'zfs_children'}</h4>";
	ui_zfs_list(undef, undef, undef, \%children);
	
	#show list of snapshots based on filesystem
	ui_list_snapshots('-d1 '.$in{'zfs'}, $can_snap_destroy ? 1 : 0);
	
	#--tasks table--
	print ui_table_start("Tasks", "width=100%", "10");
	my $zfs_task_rows = 0;
	if ($can_zfs_props) {
		my $snap_form = ui_create_snapshot($in{'zfs'});
		if ($snap_form ne '') {
			print ui_table_row("Snapshot: ", $snap_form);
			$zfs_task_rows++;
		}
		print ui_table_row("New file system: ", "<a href='create.cgi?create=zfs&parent=".u($in{'zfs'})."&xnavigation=1'>Create child file system</a>");
		$zfs_task_rows++;
		if (index($in{'zfs'}, '/') != -1) {
			print ui_table_row("Rename: ", "<a href='create.cgi?rename=".u($in{'zfs'})."&xnavigation=1'>Rename ".h($in{'zfs'})."</a>");
			$zfs_task_rows++;
		}
		if ($hash{$in{'zfs'}}{origin}{value} && $hash{$in{'zfs'}}{origin}{value} ne '-') {
			print ui_table_row("Promote: ", "This file system is a clone, ".
				ui_post_action_link('promote '.$in{zfs}, 'cmd.cgi',
				{ 'cmd' => 'promote', 'zfs' => $in{zfs}, 'xnavigation' => 1 }));
			$zfs_task_rows++;
		}
	}
	if ($can_zfs_destroy && index($in{'zfs'}, '/') != -1) {
		print ui_table_row("Destroy: ", "<a href='create.cgi?destroy_zfs=".u($in{zfs})."&xnavigation=1'>Destroy this file system</a>");
		$zfs_task_rows++;
	}
	if (!$zfs_task_rows) {
		print ui_table_row("Info", "No actions available for your ACL.");
	}
	print ui_table_end();
	if (index($in{'zfs'}, '/') != -1) {
		my %parent = find_parent($in{'zfs'});
		ui_print_footer(
			'index.cgi?mode=zfs&xnavigation=1', $text{'zfs_return'},
			'status.cgi?zfs='.u($parent{'filesystem'}).'&xnavigation=1', h($parent{'filesystem'})
		);
	} else {
		ui_print_footer('index.cgi?mode=zfs&xnavigation=1', $text{'zfs_return'});
	}
	
}

#show snapshot status
#show status of current snapshot
if ($in{'snap'})
{
	if (!is_valid_zfs_name($in{'snap'})) { error($text{'error_invalid_snap'} || "Invalid snapshot name"); }
	ui_print_header(undef, $text{'snapshot_title'}, "", undef, 1, 1);
	%snapshot = list_snapshots($in{'snap'});
	print ui_columns_start([ "Snapshot", "Used", "Refer" ]);
	foreach $key (sort(keys %snapshot)) 
	{
		my $snap_name = $snapshot{$key}{name};
		print ui_columns_row(["<a href='status.cgi?snap=".u($snap_name)."&xnavigation=1'>".h($snap_name)."</a>", h($snapshot{$key}{used}), h($snapshot{$key}{refer}) ]);
	}
	print ui_columns_end();
	ui_zfs_properties($in{'snap'});

	my $zfs = $in{'snap'};
	$zfs =~ s/\@.*//;
	
	#--tasks table--
	print ui_table_start('Tasks', 'width=100%', undef);
print ui_table_row('Differences', "<a href='diff.cgi?snap=".u($in{snap})."&xnavigation=1'>Show differences in ".h($in{'snap'})."</a>");
if ($can_zfs_props) {
	my $snap_form = ui_create_snapshot($zfs);
	if ($snap_form ne '') { print ui_table_row("Snapshot: ", $snap_form); }
	print ui_table_row("Rename: ", "<a href='create.cgi?rename=".u($in{'snap'})."&xnavigation=1'>Rename ".h($in{'snap'})."</a>");
	print ui_table_row("Send: ", ui_post_action_link('Send '.$in{'snap'}.' to gzip', 'cmd.cgi',
		{ 'cmd' => 'send', 'snap' => $in{'snap'}, 'xnavigation' => 1 })) if $config{'snap_properties'} eq '1';
	print ui_table_row('Clone:', "<a href='create.cgi?clone=".u($in{snap})."&xnavigation=1'>Clone ".h($in{'snap'})." to new file system</a>");
}
if (can_rollback()) {
	print ui_table_row('Rollback:', ui_post_action_link('Preview rollback to '.$in{'snap'}, 'cmd.cgi',
		{ 'cmd' => 'rollback', 'snapshot' => $in{'snap'}, 'xnavigation' => 1 }));
}
if ($can_snap_destroy) {
	print ui_table_row('Destroy:', ui_post_action_link('Destroy snapshot', 'cmd.cgi',
		{ 'cmd' => 'snpdestroy', 'snapshot' => $in{snap}, 'xnavigation' => 1 }), );
}
	print ui_table_end();
	%parent = find_parent($in{'snap'});
ui_print_footer('status.cgi?zfs='.u($parent{'filesystem'}).'&xnavigation=1', h($parent{'filesystem'}));
}
