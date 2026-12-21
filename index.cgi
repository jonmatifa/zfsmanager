#!/usr/bin/env perl

require './zfsmanager-lib.pl';
&ReadParse();
my $can_pool_props = has_acl_permission('upool_properties');
my $can_zfs_props = has_acl_permission('uzfs_properties');
my $can_snap_destroy = has_acl_permission('usnap_destroy');
ui_print_header(undef, $text{'index_title'}, "", undef, 1, 1, 0, "<a href='about.cgi'>About ZFS Manager</a><br />".&help_search_link("zfs, zpool", "man", "doc", "google"), undef, undef, $text{'index_version'} );

#start tabs
@tabs = ();
push(@tabs, [ "pools", "ZFS Pools", "index.cgi?mode=pools&xnavigation=1" ]);
push(@tabs, [ "zfs", "ZFS File Systems", "index.cgi?mode=zfs&xnavigation=1" ]);
if ($config{'show_snap'} =~ /1/) { push(@tabs, [ "snapshot", "Snapshots", "index.cgi?mode=snapshot&xnavigation=1" ]); }
print &ui_tabs_start(\@tabs, "mode", $in{'mode'} || $tabs[0]->[0], 1);

#start pools tab
print &ui_tabs_start_tab("mode", "pools");

ui_zpool_list();
if (($config{'pool_properties'} =~ /1/) && $can_pool_props) {
	print "<a href='create.cgi?create=zpool&xnavigation=1'>Create new pool</a>";
	print " | ";
	print "<a href='create.cgi?import=1&xnavigation=1'>Import pool</a>"; 
}
print &ui_tabs_end_tab("mode", "pools");

#start zfs tab
print &ui_tabs_start_tab("mode", "zfs");

print "<div>"; #div tags are needed for new theme apparently
ui_zfs_list();
if (($config{'zfs_properties'} =~ /1/) && $can_zfs_props) { print "<a href='create.cgi?create=zfs&xnavigation=1'>Create file system</a>"; }
print "</div>";
print &ui_tabs_end_tab("mode", "zfs");

#start snapshots tab
if ($config{'show_snap'} =~ /1/) {
print &ui_tabs_start_tab("mode", "snapshot");
ui_list_snapshots(undef, $can_snap_destroy ? 1 : 0);
if (($config{'snap_properties'} =~ 1) && $can_zfs_props) { print "<a href='create.cgi?create=snapshot&xnavigation=1'>Create snapshot</a>"; }
print &ui_tabs_end_tab("mode", "snapshot");
}

#end tabs
print &ui_tabs_end(1);

#alerts
print "<h3>Alerts: </h3>", get_alerts(), "";
require './smart-monitor.pl';
if (-f "$module_var_directory/smart-state.json") {
	my $readings = eval { read_smart_state($module_var_directory) };
	if (!$readings) {
		print "<p>SMART monitoring results are unavailable.</p>";
	} else {
		my $updated = (stat("$module_var_directory/smart-state.json"))[9];
		print "<p>Last SMART check &mdash; ".h(scalar localtime($updated))."</p>";
		print "<b>SMART readings are over 15 minutes old.</b>" if time - $updated > 900;
		for my $id (sort keys %$readings) {
			my $r = $readings->{$id};
			next if $r->{level} eq 'OK';
			print "<p><b>".h($r->{level})."</b> ".h("$id ($r->{disk}) $r->{temp}, SMART $r->{health}")."</p>";
		}
	}
} else {
	print "<p>No scheduled SMART readings yet.</p>";
}
my $cron = smart_cron_command($config_directory, $^X, $module_name, $ENV{'MINISERV_CONFIG'});
print '<details'.(-f "$module_var_directory/smart-state.json" ? '' : ' open').'><summary>SMART monitoring schedule</summary>';
print '<p>In System &rarr; Scheduled Cron Jobs, run this command as root every five minutes. Replace any previous version-specific command.</p>';
print '<pre style="white-space:pre-wrap;overflow-wrap:anywhere;user-select:all">'.h($cron).'</pre></details>';

ui_print_footer("index.cgi?xnavigation=1", $text{'index'});
