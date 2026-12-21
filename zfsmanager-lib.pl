BEGIN { push(@INC, ".."); };
use WebminCore;
use POSIX qw(strftime WNOHANG);
use IO::Select;
init_config();
foreign_require("mount", "mount-lib.pl");
my %access = &get_module_acl();

sub h {
	my ($s) = @_;
	$s = '' if !defined $s;
	return &html_escape($s);
}

sub u {
	my ($s) = @_;
	$s = '' if !defined $s;
	return &urlize($s);
}

sub js_escape {
	my ($s) = @_;
	$s = '' if !defined $s;
	$s =~ s/\\/\\\\/g;
	$s =~ s/'/\\'/g;
	$s =~ s/"/\\"/g;
	$s =~ s/\r/\\r/g;
	$s =~ s/\n/\\n/g;
	$s =~ s/\x{2028}/\\u2028/g;
	$s =~ s/\x{2029}/\\u2029/g;
	return $s;
}

sub shell_quote {
	my ($s) = @_;
	return "''" if !defined $s || $s eq '';
	$s =~ s/'/'\\''/g;
	return "'$s'";
}

sub _sha256_hex
{
	my ($data) = @_;
	$data = '' if !defined $data;
	my $hex = undef;
	eval {
		require Digest::SHA;
		$hex = Digest::SHA::sha256_hex($data);
	};
	if (!$hex) {
		my $sum = 0;
		foreach my $c (split(//, $data)) {
			$sum = (($sum * 33) + ord($c)) & 0xFFFFFFFF;
		}
		$hex = sprintf("%08x", $sum);
	}
	return $hex;
}

sub get_csrf_secret
{
	if (!$config{'csrf_secret'}) {
		my $seed = join("|",
			time(), $$, rand(), ($ENV{'REMOTE_ADDR'} || ''), ($ENV{'HTTP_USER_AGENT'} || '')
		);
		$config{'csrf_secret'} = _sha256_hex($seed);
		save_module_config();
	}
	return $config{'csrf_secret'};
}

sub csrf_token
{
	my $sid = '';
	$sid = $main::session_id if (defined $main::session_id && $main::session_id ne '');
	$sid = $ENV{'SESSION_ID'} if (!$sid && defined $ENV{'SESSION_ID'});
	$sid = $ENV{'HTTP_COOKIE'} if (!$sid && defined $ENV{'HTTP_COOKIE'});
	my $user = $remote_user || $ENV{'REMOTE_USER'} || '';
	my $secret = get_csrf_secret();
	return _sha256_hex(join("|", $secret, $sid, $user));
}

sub verify_csrf_token
{
	my ($token) = @_;
	return 0 if (!defined $token || $token eq '');
	my $expected = csrf_token();
	foreach my $t (split(/\0/, $token)) {
		next if (!defined($t) || $t eq '');
		return 1 if ($t eq $expected);
	}
	return 0;
}

sub ui_csrf_hidden
{
	return ui_hidden('csrf_token', csrf_token());
}

sub is_post_request
{
	return (($ENV{'REQUEST_METHOD'} || '') =~ /^POST$/i) ? 1 : 0;
}

sub require_post_csrf
{
	my ($label) = @_;
	$label ||= 'Invalid request';
	if (!is_post_request()) {
		error($label.": POST request required");
	}
	if (!verify_csrf_token($in{'csrf_token'})) {
		error($label.": invalid CSRF token");
	}
}

our $ui_post_action_link_counter = 0;
sub ui_post_action_link
{
	my ($label, $script, $params, $confirm_text) = @_;
	$params ||= {};
	$script ||= 'cmd.cgi';
	$ui_post_action_link_counter++;
	my $id = "zfsmgr_post_".$ui_post_action_link_counter;
	my $confirm_attr = '';
	if (defined $confirm_text && $confirm_text ne '') {
		my $msg = js_escape($confirm_text);
		$confirm_attr = " onclick=\\\"return confirm('".$msg."');\\\"";
	}
	my $rv = "<form id='".h($id)."' action='".h($script)."' method='post' style='display:inline; margin:0; padding:0;'>";
	foreach my $k (sort keys %{$params}) {
		$rv .= ui_hidden($k, $params->{$k});
	}
	$rv .= ui_csrf_hidden();
	$rv .= "<button type='submit' style='background:none;border:none;padding:0;margin:0;color:#06c;text-decoration:underline;cursor:pointer;font:inherit;line-height:inherit;'".$confirm_attr.">".h($label)."</button>";
	$rv .= "</form>";
	return $rv;
}

sub is_valid_pool_name
{
	my ($name) = @_;
	return 0 if (!defined $name || $name eq '');
	return $name =~ /^[a-zA-Z0-9._-]+$/ ? 1 : 0;
}

sub is_valid_zfs_name
{
	my ($name) = @_;
	return 0 if (!defined $name || $name eq '');
	return $name =~ /^[a-zA-Z0-9._\-\/\@:]+$/ ? 1 : 0;
}

sub is_valid_property_name
{
	my ($name) = @_;
	return 0 if (!defined $name || $name eq '');
	return $name =~ /^[a-zA-Z0-9._\-:\@]+$/ ? 1 : 0;
}

sub is_valid_action_name
{
	my ($name) = @_;
	return 0 if (!defined $name || $name eq '');
	return $name =~ /^[a-z][a-z0-9-]*$/ ? 1 : 0;
}

sub is_valid_vdev_name
{
	my ($name) = @_;
	return 0 if (!defined $name || $name eq '');
	return $name =~ /^[a-zA-Z0-9._\-\/:\@]+$/ ? 1 : 0;
}

sub is_valid_dev_index
{
	my ($idx) = @_;
	return 0 if (!defined $idx || $idx eq '');
	return $idx =~ /^\d+$/ ? 1 : 0;
}

sub has_acl_permission
{
	my ($flag) = @_;
	return 1 if (!defined $flag || $flag eq '');
	my %acl = get_module_acl();
	return 1 if (!defined $acl{$flag});
	return $acl{$flag} =~ /^(?:1|yes|on|true)$/i ? 1 : 0;
}

sub can_rollback {
    return 0 if defined $config{'rollback'} && $config{'rollback'} ne '1';
    return $config{'zfs_properties'} eq '1' && has_acl_permission('uzfs_properties')
        && has_acl_permission('uzfs_destroy') && has_acl_permission('urollback');
}

sub require_acl_permission
{
	my ($flag, $label) = @_;
	return if has_acl_permission($flag);
	$label ||= 'Permission denied';
	error($label);
}

sub _parse_zfs_list_args {
	my ($argstr) = @_;
	my @flags = ();
	my $target = undef;
	return (\@flags, undef) if !defined $argstr || $argstr eq '';
	my @parts = split(/\s+/, $argstr);
	foreach my $p (@parts) {
		next if $p eq '';
		if ($p =~ /^-r$/) {
			push(@flags, '-r');
			next;
		}
		if ($p =~ /^-d(\d+)$/) {
			push(@flags, "-d$1");
			next;
		}
		if ($p =~ /^-rd(\d+)$/) {
			push(@flags, '-r', "-d$1");
			next;
		}
		$target = defined($target) ? "$target $p" : $p;
	}
	return (\@flags, $target);
}

sub properties_list
#return hash of properties that can be set manually and their data type
{
my %list = ('atime' => 'boolean', 'devices' => 'boolean', 'exec' => 'boolean', 'nbmand' => 'boolean', 'readonly' => 'boolean', 'setuid' => 'boolean', 'shareiscsi' => 'boolean', 'utf8only' => 'boolean', 'vscan' => 'boolean', 'zoned' => 'boolean', 'relatime' => 'boolean', 'overlay' => 'boolean',
			'aclinherit' => 'discard, noallow, restricted, passthrough, passthrough-x', 'aclmode' => 'discard, groupmask, passthrough', 'casesensitivity' => 'sensitive, insensitive, mixed', 'checksum' => 'on, off, fletcher2, fletcher4, sha256', 'compression' => 'on, off, lzjb, lz4, gzip, gzip-1, gzip-2, gzip-3, gzip-4, gzip-5, gzip-6, gzip-7, gzip-8, gzip-9, zle, zstd, zstd-1, zstd-2, zstd-3, zstd-4, zstd-5, zstd-6, zstd-7, zstd-8, zstd-9, zstd-10, zstd-11, zstd-12, zstd-13, zstd-14, zstd-15, zstd-16, zstd-17, zstd-18, zstd-19', 'copies' => '1, 2, 3', 'dedup' => 'on, off, verify, sha256', 'logbias' => 'latency, throughput', 'normalization' => 'none, formC, formD, formKC, formKD', 'primarycache' => 'all, none, metadata', 'secondarycache' => 'all, none, metadata', 'snapdir' => 'hidden, visible', 'snapdev' => 'hidden, visible', 'sync' => 'standard, always, disabled', 'xattr' => 'on, off, sa', 'com.sun:auto-snapshot' => 'true, false', 'acltype' => 'noacl, posixacl', 'redundant_metadata' => 'all, most', 'recordsize' => '512, 1K, 2K, 4K, 8K, 16K, 32K, 64K, 128K, 256K, 512K, 1M', 'canmount' => 'on, off, noauto',
			'redundant_metadata' => 'all, most', 'recordsize' => '512, 1K, 2K, 4K, 8K, 16K, 32K, 64K, 128K, 256K, 512K, 1M, 2M, 4M', 'canmount' => 'on, off, noauto',
			'keylocation' => 'text', 'keystatus' => 'special','quota' => 'text', 'refquota' => 'text', 'reservation' => 'text', 'refreservation' => 'text', 'volsize' => 'text', 'filesystem_limit' => 'text', 'snapshot_limit' => 'text', 
			'mountpoint' => 'special', 'sharesmb' => 'special', 'sharenfs' => 'special', 'mounted' => 'special', 'context' => 'special', 'defcontext' => 'special', 'fscontext' => 'special', 'rootcontext' => 'special', 'volblocksize' => '512, 1K, 2K, 4K, 8K, 16K, 32K, 64K, 128K');
return %list;
}

sub pool_properties_list
{
my %list = ('autoexpand' => 'boolean', 'autoreplace' => 'boolean', 'autotrim' => 'boolean', 'delegation' => 'boolean', 'listsnapshots' => 'boolean', 'multihost' => 'boolean',
			'failmode' => 'wait, continue, panic', 'compatibility' => 'text', 'dedup_table_quota' => 'text',
			'altroot' => 'text', 'bootfs' => 'text', 'cachefile' => 'text', 'comment' => 'text', 'version' => 'text');
return %list;
}

sub is_documented_property
{
my ($property) = @_;
our %doc_props;
if (!%doc_props) {
	foreach my $key (keys %text) {
		if ($key =~ /^prop_(.+)$/) {
			$doc_props{$1} = 1;
		}
	}
	$doc_props{'feature@*'} = 1;
	my %zfs_props = properties_list();
	my %pool_props = pool_properties_list();
	foreach my $k (keys %zfs_props, keys %pool_props) {
		$doc_props{$k} = 1;
	}
}
return ($doc_props{$property} || $property =~ /^feature@[A-Za-z0-9_]+$/) ? 1 : 0;
}

sub create_opts #options and defaults when creating new pool or filesystem
{
my %list = (
    'atime'       => 'off',
    'compression' => 'lz4',
    'xattr'       => 'sa',
    'recordsize'  => '128K',
    'acltype'     => 'nfsv4',
    'aclinherit'  => 'passthrough',
    'aclmode'     => 'passthrough',
    'sync'        => 'disabled',
    'canmount'    => 'on',
    'exec'        => 'on',
);
return %list;
}

sub has_command
{
my ($cmd) = @_;
return 0 if (!$cmd);
my $rc = system("command -v ".shell_quote($cmd)." >/dev/null 2>&1");
return $rc == 0 ? 1 : 0;
}

sub acl_inherit_missing_tools
{
my @missing = ();
if ($^O eq 'freebsd') {
	push(@missing, 'getfacl') if (!has_command('getfacl'));
	push(@missing, 'setfacl') if (!has_command('setfacl'));
} else {
	push(@missing, 'nfs4_getfacl') if (!has_command('nfs4_getfacl'));
	push(@missing, 'nfs4_setfacl') if (!has_command('nfs4_setfacl'));
}
return @missing;
}

sub acl_inherit_flags_cmd
{
my ($dataset) = @_;
return undef if (!$dataset);
my $q_dataset = shell_quote($dataset);
my $cmd = 'acltype=$(zfs get -H -o value acltype ' . $q_dataset . ' 2>/dev/null); '.
          'mp=$(zfs get -H -o value mountpoint ' . $q_dataset . ' 2>/dev/null); '.
          'if [ "$acltype" = "nfsv4" ] && [ -n "$mp" ] && '.
          '[ "$mp" != "-" ] && [ "$mp" != "none" ]; then ';
if ($^O eq 'freebsd') {
	$cmd .= 'if command -v getfacl >/dev/null 2>&1 && command -v setfacl >/dev/null 2>&1; then '.
	        'po=$(getfacl "$mp" 2>/dev/null | awk -F: "/^[[:space:]]*owner@/{print \\$2; exit}"); '.
	        'pg=$(getfacl "$mp" 2>/dev/null | awk -F: "/^[[:space:]]*group@/{print \\$2; exit}"); '.
	        'pe=$(getfacl "$mp" 2>/dev/null | awk -F: "/^[[:space:]]*everyone@/{print \\$2; exit}"); '.
	        'if [ -n "$po" ] && [ -n "$pg" ] && [ -n "$pe" ]; then '.
	        'setfacl -m "owner@:$po:fd-----:allow" -m "group@:$pg:fd-----:allow" -m "everyone@:$pe:fd-----:allow" "$mp"; '.
	        'fi; '.
	        'fi; ';
} else {
	$cmd .= 'if command -v nfs4_getfacl >/dev/null 2>&1 && command -v nfs4_setfacl >/dev/null 2>&1; then '.
	        'po=$(nfs4_getfacl "$mp" 2>/dev/null | awk -F: "/OWNER@/{print \\$4; exit}"); '.
	        'pg=$(nfs4_getfacl "$mp" 2>/dev/null | awk -F: "/GROUP@/{print \\$4; exit}"); '.
	        'pe=$(nfs4_getfacl "$mp" 2>/dev/null | awk -F: "/EVERYONE@/{print \\$4; exit}"); '.
	        'if [ -n "$po" ] && [ -n "$pg" ] && [ -n "$pe" ]; then '.
	        'nfs4_setfacl -a "A::OWNER@:$po:fd-----:allow" -a "A::GROUP@:$pg:fd-----:allow" -a "A::EVERYONE@:$pe:fd-----:allow" "$mp"; '.
	        'fi; '.
	        'fi; ';
}
$cmd .= "fi";
return $cmd;
}

sub get_zfsmanager_config
{
my $lref = &read_file_lines($module_config_file);
my %rv;
my $lnum = 0;
foreach my $line (@$lref) {
    my ($n, $v) = split(/=/, $line, 2);
    if ($n) {
	  $rv{$n} = $v;
      }
    $lnum++;
    }
return %rv;
}

#determine if a property can be edited
sub can_edit
{
my ($zfs, $property) = @_;
%conf = get_zfsmanager_config();
%zfs_props = properties_list();
%pool_props = pool_properties_list();
return 0 if (!is_documented_property($property));
if ($zfs) {
	return 0 if (!has_acl_permission('uzfs_properties'));
	my %type = zfs_get($zfs, 'type');
	if ($type{$zfs}{type}{value} =~ 'snapshot') { return 0; }
	if (($zfs_props{$property}) && ($config{'zfs_properties'} =~ /1/)) { return 1; }
	return 0;
}
return 0 if (!has_acl_permission('upool_properties'));
return 1 if ($property =~ /^feature@[A-Za-z0-9_]+$/ && $config{'pool_properties'} =~ /1/);
if (($pool_props{$property}) && ($config{'pool_properties'} =~ /1/)) { return 1; }
return 0;
}

sub list_zpools
{
my ($pool) = @_;
my %hash=();
my $cols = "name,".$config{'list_zpool'};
my $cmd = "zpool list -H -o ".shell_quote($cols);
if (defined $pool && $pool ne "") {
	$cmd .= " ".shell_quote($pool);
}
$list=`$cmd`;

open my $fh, "<", \$list;
while (my $line =<$fh>)
{
    chomp ($line);
	my @props = split(" ", $line);
        $ct = 1;
        foreach $prop (split(",", $config{'list_zpool'})) {
                $hash{$props[0]}{$prop} = $props[$ct];
                $ct++;
        }

}
return %hash;
}

sub list_zfs
{
#zfs list
my ($zfs) = @_;
my %hash=();
my $cols = "name,".$config{'list_zfs'};
my ($flags, $target) = _parse_zfs_list_args($zfs);
my $cmd = "zfs list -H -o ".shell_quote($cols);
if (@{$flags}) {
	$cmd .= " ".join(" ", @{$flags});
}
if (defined $target && $target ne "") {
	$cmd .= " ".shell_quote($target);
}
$list=`$cmd`;

open my $fh, "<", \$list;
while (my $line =<$fh>)
{
	chomp ($line);
	my @props = split(/\t/, $line, -1);
	$ct = 1;
	foreach $prop (split(",", $config{'list_zfs'})) { 
		$hash{$props[0]}{$prop} = $props[$ct];
		$ct++;
	}
}
return %hash;
}

sub list_snapshots
{
my ($snap) = @_;
my %hash = ();
my $cols = "name,".$config{'list_snap'};
my ($flags, $target) = _parse_zfs_list_args($snap);
my $cmd = "zfs list -t snapshot -H -o ".shell_quote($cols)." -s creation";
if (@{$flags}) {
	$cmd .= " ".join(" ", @{$flags});
}
if (defined $target && $target ne "") {
	$cmd .= " ".shell_quote($target);
}
$list=`$cmd`;
my $idx = 0;
open my $fh, "<", \$list;
while (my $line =<$fh>)
{
    chomp ($line);
    next if ($line eq '');
    my @props = split("\x09", $line);
    my $ct = 0;
    foreach $prop (split(",", "name,".$config{'list_snap'})) {
	    $hash{sprintf("%05d", $idx)}{$prop} = $props[$ct];
            $ct++;
    }
    $idx++;
}
return %hash;
}

sub get_alerts
{
my $alerts = `zpool status -x`;
my %status = ();
my $pool = ();
if ($alerts =~ /all pools are healthy/)
{
	return $alerts;
} else
{
	open my $fh, "<", \$alerts;
	while (my $line =<$fh>)
	{
		chomp ($line);
		$line =~ s/^\s*(.*?)\s*$/$1/;
		my($key, $value) = split(/:/, $line);
		$key =~ s/^\s*(.*?)\s*$/$1/;
		$value =~ s/^\s*(.*?)\s*$/$1/;
		if (($key =~ 'pool') && ($value))
		{
			$pool = $value;
			$status = ( $value );
		} elsif ((($key =~ 'state') || ($key =~ 'errors')) && ($value))
		{
			$status{$pool}{$key} = $value;
		}
	}
	my $out = "<b>";
	foreach $key (sort(keys %status))
	{
		%zstat = zpool_status($key);
		my $key_html = h($key);
		my $state_html = h($zstat{0}{state});
		my $errors_html = h($zstat{0}{errors});
		$out .= "pool \'".$key_html."\' is ".$state_html." with ".$errors_html."<br />";
		if ($zstat{0}{status}) { $out .= "status: ".h($zstat{0}{status})."<br />"; }
		$out .= "<br />";
	}
	$out .= "</b>";
	return $out;
}
}

sub pool_status_output
{
my ($pool)=@_;
local $ENV{LC_ALL} = 'C';
my $cmdline = "zpool status";
if (defined $pool && $pool ne "") {
	$cmdline .= " ".shell_quote($pool);
}
my $output = `$cmdline 2>&1`;
error(h($output || 'Unable to read pool status')) if $? != 0;
return $output;
}

sub zpool_status
{
my ($pool, $cmd) = @_;
my %status;
$cmd = pool_status_output($pool) unless defined $cmd;
my @lines = split(/\n/, $cmd);

$status{0}{pool} = $pool;
my $in_config = 0;
my $devs = 1;
my @groups;

foreach my $line (@lines) {
    chomp ($line);
    if ($line =~ /^\s*pool:\s+(.*)/) { $status{0}{pool} = $1; }
    elsif ($line =~ /^\s*state:\s+(.*)/) { $status{0}{state} = $1; }
    elsif ($line =~ /^\s*scan:\s+(.*)/) { $status{0}{scan} = $1; }
    elsif ($line =~ /^\s*status:\s+(.*)/) { $status{0}{status} .= $1 . " "; }
    elsif ($line =~ /^\s*action:\s+(.*)/) { $status{0}{action} .= $1 . " "; }
    elsif ($line =~ /^\s*see:\s+(.*)/) { $status{0}{see} = $1; }
    elsif ($line =~ /^\s*errors:\s+(.*)/) { $status{0}{errors} = $1; }
    elsif ($line =~ /^\s*config:/) { $in_config = 1; next; }
    
    if ($in_config) {
        next if ($line =~ /^\s*NAME\s+/);
        next if ($line =~ /^\s*$/);
        last if ($line =~ /^\s*errors:/);
        
        my $trimmed = $line;
        $trimmed =~ s/^\s+//;
        my ($name, $state, $read, $write, $cksum) = split(/\s+/, $trimmed);
        
        next unless $name;
        
        if ($name eq $status{0}{pool}) {
            $status{0}{name} = $name;
            $status{0}{read} = $read;
            $status{0}{write} = $write;
            $status{0}{cksum} = $cksum;
        } else {
             my $indent = length($line) - length($trimmed);
             pop @groups while @groups && $groups[-1][0] >= $indent;
             my $parent = @groups ? $groups[-1][1] : 'pool';
             push @groups, [$indent, $devs] if is_vdev_group($name);
             $status{$devs} = {name => $name, state => $state, read => $read, write => $write, cksum => $cksum, parent => $parent};
             $devs++;
        }
    }
}
return %status;
}

sub get_pool_details
{
my %info;
my $current_pool = undef;
my $in_config = 0;

# 1. Parse zpool status for Health and RAID level
my ($status_output) = @_;
$status_output = pool_status_output() unless defined $status_output;

foreach my $line (split(/\n/, $status_output)) {
    if ($line =~ /^\s*pool:\s*(\S+)/) {
        $current_pool = $1;
        $info{$current_pool} = { raid => 'BASIC', health => 'UNKNOWN' };
        $in_config = 0;
        next;
    }

    # Skip lines if we're not inside a pool's status block
    next unless $current_pool;

    if ($current_pool && $line =~ /^\s*state:\s*(\S+)/) {
        $info{$current_pool}->{health} = $1;
    }

    if ($line =~ /^\s*config:/) {
        $in_config = 1;
        next;
    }

    # Stop parsing when the config section ends
    # A non-indented, non-empty line (like "errors:") signifies the end of the config block.
    if ($in_config && $line =~ /^\S/) {
        $in_config = 0;
        next;
    }

    if ($in_config && $current_pool) {
        my $trimmed = $line;
        $trimmed =~ s/^\s+//;
        my ($name) = split(/\s+/, $trimmed);
        
        # Find the first vdev that defines the RAID level (mirror, raidz, etc.)
        if ($info{$current_pool}->{raid} eq 'BASIC' && $name =~ /^(mirror|raidz\d*|draid)/) {
            my ($raid_type) = ($name =~ /^(mirror|raidz\d*|draid\d*)/);
            if ($raid_type) {
                $info{$current_pool}->{raid} = uc($raid_type);
            }
        }
    }
}

return %info;
}

sub from_iec {
    my ($size_str) = @_;
    return 0 unless defined $size_str && $size_str =~ /^([\d\.]+)([KMGTP]?)/i;
    my $num = $1;
    my $unit = uc($2 || '');
    my %multipliers = (
        '' => 1,
        'K' => 1024,
        'M' => 1024**2,
        'G' => 1024**3,
        'T' => 1024**4,
        'P' => 1024**5,
    );
    return $num * ($multipliers{$unit} || 1);
}

sub to_iec {
    my ($bytes) = @_;
    return '0B' if !$bytes || $bytes == 0;
    my @units = ('B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB');
    my $i = 0;
    while ($bytes >= 1024 && $i < $#units) {
        $bytes /= 1024;
        $i++;
    }
    # Use sprintf to format to 2 decimal places for non-byte values
    return $i == 0 ? int($bytes).'B' : sprintf("%.2f%s", $bytes, $units[$i]);
}

#zfs_get($pool, $property)
sub zfs_get
{
my ($zfs, $property) = @_;
if (!defined($property) || $property eq "") { $property = "all"; }
my %hash=();
my $cmd = "zfs get -H ".shell_quote($property);
if (defined $zfs && $zfs ne "") {
	$cmd .= " ".shell_quote($zfs);
}
my $get=`$cmd`;
open my $fh, "<", \$get;
while (my $line =<$fh>)
{
    chomp ($line);
    my($name, $property, $value, $source) = split(/\t/, $line);
	$hash{$name}{$property} = { value => $value, source => $source };
}
return %hash;
}

#zpool_get($pool, $property)
sub zpool_get
{
my ($pool, $property) = @_;
if (!defined($property) || $property eq "") { $property = "all"; }
my %hash=();
my $cmd = "zpool get -H ".shell_quote($property);
if (defined $pool && $pool ne "") {
	$cmd .= " ".shell_quote($pool);
}
my $get=`$cmd`;
return () if $? != 0;

open my $fh, "<", \$get;
while (my $line =<$fh>)
{
    chomp ($line);
	my($name, $property, $value, $source) = split(/\t/, $line);
	$hash{$name}{$property} = { value => $value, source => $source };
}
return %hash;
}

sub zpool_imports
{
my ($dir, $destroyed) = @_;
our $zpool_imports_error;
$zpool_imports_error = undef;
my %status = ();
my $cmdline = "zpool import";
if ($dir) {
	$cmdline .= " -d ".shell_quote($dir);
}
if (defined($destroyed)) {
	$cmdline .= " -D";
}
 $cmdline =~ s/\s+/ /g;
 $cmdline =~ s/\s+$//;
my ($exit, $timed_out, @out) = run_cmd_with_timeout($cmdline, 30);
if ($timed_out) {
	$zpool_imports_error = "zpool import timed out.";
	return %status;
}
my $cmd = join("\n", @out);
 if ($cmd eq "") {
 	$zpool_imports_error = "zpool import returned no output.";
 }
if ($exit != 0 && !$cmd) {
	$zpool_imports_error = "zpool import failed.";
}
$count = 0;
my %current;
foreach my $line (split(/\n/, $cmd)) {
	if ($line =~ /^\s*pool:\s*(\S+)/) {
		if ($current{'pool'}) {
			$status{$count++} = { %current };
		}
		%current = ();
		$current{'pool'} = $1;
	}
	elsif ($line =~ /^\s*id:\s*(\S+)/) {
		$current{'id'} = $1;
	}
	elsif ($line =~ /^\s*state:\s*(.+)$/) {
		my $st = $1;
		$st =~ s/^\s+|\s+$//g;
		$current{'state'} = $st;
	}
}
if ($current{'pool'}) {
	$status{$count++} = { %current };
}
return %status;
}

sub diff
{
my ($snap, $parent) = @_;
return () if (!defined $snap || $snap eq "");
my $cmd = "zfs diff -FH ".shell_quote($snap);
my $output = `$cmd 2>&1`;
error(h($output || 'Unable to compare snapshot')) if $? != 0;
return split("\n", $output);
}


sub list_disk_ids
{
	my ($filter_boot, $filter_used) = @_;
	# Default filter_boot to 1 (hide boot) if not specified, to match legacy behavior
	$filter_boot = 1 if !defined $filter_boot;

	my %hash;
	use Cwd 'abs_path';

	# 1. Get ZFS devices cache
	my ($pools, $zfs_devices) = build_zfs_devices_cache();

	# 2. Get a list of all block devices (disks and partitions) on the system.
	my @all_devices;
	my %parent_disks;
	my %class_info;
	my %geom_partitions;

	if ($^O eq 'linux') {
		my @lines = `lsblk -P -o NAME,TYPE,FSTYPE,LABEL,PARTLABEL,PARTTYPE,UUID,PARTUUID,SIZE,PKNAME 2>/dev/null`;
		foreach my $line (@lines) {
			my %row = ();
			while ($line =~ /(\w+)="([^"]*)"/g) {
				$row{$1} = $2;
			}
			my $name = $row{'NAME'};
			next unless $name;
			my $dev_path = "/dev/$name";
			push @all_devices, $dev_path;

			if ($row{'TYPE'} eq 'disk') {
				$parent_disks{$dev_path} = 1;
			}

			my $base = $row{'PKNAME'} || $name;
			my $part_num = ($name =~ /(\d+)$/) ? $1 : undef;

			my ($fmt, $usage, $role) = classify_partition_row(
				'base_device' => $base,
				'part_name'   => $name,
				'part_num'    => $part_num,
				'part_label'  => $row{'PARTLABEL'} || $row{'LABEL'},
				'entry_part_type' => $row{'FSTYPE'} || $row{'PARTTYPE'},
				'entry_rawtype'   => $row{'PARTTYPE'},
				'size_human'      => $row{'SIZE'},
				'zfs_devices'     => $zfs_devices
			);
			$class_info{$dev_path} = {
				format => $fmt,
				usage => $usage,
				role => $role
			};
		}
	}
	elsif ($^O eq 'freebsd') {
		# For FreeBSD, use sysctl to get disks, and gpart to get partitions.
		my @disks = split(' ', `sysctl -n kern.disks 2>/dev/null`);
		foreach my $disk (@disks) {
			push @all_devices, "/dev/$disk";
			$parent_disks{"/dev/$disk"} = 1;

			my $ds = get_disk_structure($disk);
			if ($ds && $ds->{'entries'}) {
				foreach my $entry (@{$ds->{'entries'}}) {
					next unless $entry->{'type'} eq 'partition';

					my $idx = $entry->{'index'};
					my $p_name;
					if ($ds->{'partitions'} && $ds->{'partitions'}->{$idx}) {
						$p_name = $ds->{'partitions'}->{$idx}->{'name'};
					}
					unless ($p_name) {
						my $sep = ($ds->{'scheme'} =~ /GPT/i) ? 'p' : 's';
						$p_name = $disk . $sep . $idx;
					}
					my $dev_path = "/dev/$p_name";
					push @all_devices, $dev_path;

					my ($fmt, $usage, $role) = classify_partition_row(
						'base_device' => $disk,
						'scheme' => $ds->{'scheme'},
						'part_num' => $idx,
						'part_name' => $p_name,
						'part_label' => $entry->{'label'},
						'entry_part_type' => $entry->{'part_type'},
						'entry_rawtype' => $entry->{'rawtype'},
						'size_blocks' => $entry->{'size'},
						'size_human' => $entry->{'size_human'},
						'zfs_devices' => $zfs_devices
					);
					$class_info{$dev_path} = {
						format => $fmt,
						usage => $usage,
						role => $role
					};
				}
			}
		}
		# Check for GEOM mirror/stripe components
		foreach my $geom_cmd ("gmirror", "gstripe") {
			my $out = `$geom_cmd status 2>/dev/null`;
			while ($out =~ /\s+([a-z]+\d+p?\d*)\s+\(/g) {
				$geom_partitions{"/dev/$1"} = 1;
			}
		}
	}

	# 3. Identify parent disks that contain partitions.
	my %parents_with_partitions;
	foreach my $dev (@all_devices) {
		next if $parent_disks{$dev};
		my $parent;
		if ($dev =~ m{^(/dev/nvme\d+n\d+)p\d+$}) {
			$parent = $1;  # NVMe partition
		} elsif ($dev =~ m{^(/dev/[a-z]+\d+)p\d+$}) {
			$parent = $1;  # FreeBSD style (ada0p1 -> ada0)
		} elsif ($dev =~ m{^(/dev/[a-z]+)\d+$}) {
			$parent = $1;  # Linux style (sda1 -> sda)
		}
		if ($parent && $parent_disks{$parent}) {
			$parents_with_partitions{$parent} = 1;
		}
	}

	# 3.5. Build a map of canonical paths to /dev/disk/by-id names
	my %by_id_map;
	if (opendir(my $dh, "/dev/disk/by-id")) {
		while (my $entry = readdir($dh)) {
			next if $entry =~ /^\./;
			next unless $entry =~ /^(nvme|ata|scsi|wwn)-/;
			my $path = "/dev/disk/by-id/$entry";
			my $real = abs_path($path);
			if (!exists $by_id_map{$real}) {
				$by_id_map{$real} = $path;
			} else {
				# Prefer nvme > ata > scsi > wwn
				my $curr = $by_id_map{$real};
				my $score_curr = ($curr =~ /nvme/) ? 4 : ($curr =~ /ata/) ? 3 : ($curr =~ /scsi/) ? 2 : 1;
				my $score_new = ($entry =~ /nvme/) ? 4 : ($entry =~ /ata/) ? 3 : ($entry =~ /scsi/) ? 2 : 1;
				if ($score_new > $score_curr) { $by_id_map{$real} = $path; }
			}
		}
		closedir($dh);
	}

	# 4. Build the final list for the UI.
	foreach my $device (sort @all_devices) {
		# Skip parent disks that have partitions - only show partitions
		next if $parents_with_partitions{$device};
		my $canonical_device = -e $device ? abs_path($device) : $device;
		my $display_device = $by_id_map{$canonical_device} || $device;
		my ($model, $serial, undef, $size) = get_disk_details($device);
		my $desc = "";
		if ($model ne "-" || $serial ne "-") {
			$desc = " ($size) ($model, $serial)";
		}

		my $display_text = "$display_device$desc";
		my $display_html = h($display_text);
		my $html_label = $display_html;

		if (my $info = $class_info{$device}) {
			if ($filter_boot && $info->{'role'} =~ /Boot/i) {
				next;
			}

			my $is_used = 0;
			my $usage_txt = $info->{'usage'} || '';
			if ($usage_txt =~ /In ZFS pool/i) { $is_used = 1; }
			elsif ($usage_txt =~ /ZFS label .*inactive/i) { $is_used = 0; }
			elsif ($usage_txt =~ /Unused|No usage/i) { $is_used = 0; }
			elsif ($info->{'format'} eq 'Swap') { $is_used = 1; }
			elsif ($geom_partitions{$device}) { $is_used = 1; }
			elsif ($usage_txt ne '') { $is_used = 1; }

			if ($filter_used && $is_used) { next; }

			if ($is_used && $usage_txt ne '') {
				$html_label = "<span style='color:red;'>$display_html [" . h($info->{'usage'}) . "]</span>";
			} elsif ($info->{'format'} eq 'Swap') {
				$html_label = "<span style='color:red;'>$display_html [SWAP]</span>";
			} elsif ($geom_partitions{$device}) {
				$html_label = "<span style='color:red;'>$display_html [GEOM]</span>";
			} else {
				if ($info->{'usage'}) {
					if ($info->{'usage'} =~ /Unused|No usage/i) {
						$html_label .= " [Available]";
					} else {
						$html_label .= " [" . h($info->{'usage'}) . "]";
					}
				}
			}
		} else {
			# Fallback (Linux or unclassified)
			my $zfs_info = _find_in_zfs($zfs_devices, $device, $canonical_device);
			if ($filter_used && ($zfs_info || $geom_partitions{$device})) { next; }

			if ($zfs_info) {
				$html_label = "<span style='color:red;'>$display_html [" . h($zfs_info->{'pool'}) . "]</span>";
			} elsif ($geom_partitions{$device}) {
				$html_label = "<span style='color:red;'>$display_html [GEOM]</span>";
			}
		}

		$hash{'byid'}{$html_label} = $display_device;
	}
	return \%hash;
}

sub cmd_create_zfs
#deprecated
{
my ($zfs, $options)  = @_;
my $opts = "";
my %createopts = create_opts();
$createopts{'volblocksize'} = '16k';
if (${$options}{'sparse'}) { $opts .= "-s "; }
delete ${$options}{'sparse'};
my $is_zvol = 0;
my $vol_size = undef;
if (${$options}{'zvol'}) { 
	$is_zvol = 1;
	$vol_size = ${$options}{'zvol'};
	delete ${$options}{'zvol'};
}
my %zvol_invalid = map { $_ => 1 } qw(aclinherit aclmode acltype atime canmount exec filesystem_limit mountpoint quota recordsize setuid snapshot_limit version xattr zoned casesensitivity normalization utf8only overlay);
foreach $key (sort(keys %${options}))
{
	next if ($is_zvol && $zvol_invalid{$key});
	next if (!defined ${$options}{$key});
	my $val = ${$options}{$key};
	next if (defined($createopts{$key}) && $val =~ /default/);
	$opts .= ' -o '.shell_quote($key.'='.$val);
}
my $cmd="zfs create $opts";
if ($is_zvol && defined $vol_size) {
	$cmd .= " -V ".shell_quote($vol_size);
}
$cmd .= " ".shell_quote($zfs);
return $cmd;
}

sub cmd_create_zpool
#deprecated
{
my ($pool, $vdev, $devs, $options, $poolopts, $force) = @_;
my $opts = "";
foreach $key (sort(keys %{$poolopts}))
{
	next if (!defined ${$poolopts}{$key});
	my $val = ${$poolopts}{$key};
	next if ($val =~ /default/);
	$opts .= ' -o '.shell_quote($key.'='.$val);
}
foreach $key (sort(keys %{$options}))
{
	next if (!defined ${$options}{$key});
	my $val = ${$options}{$key};
	next if ($val =~ /default/);
	$opts .= ' -O '.shell_quote($key.'='.$val);
}
my $cmd="zpool create";
if ($force) { $cmd .= " $force"; }
$cmd .= $opts;
$cmd .= " ".shell_quote($pool);
if ($vdev) {
	$cmd .= " ".shell_quote($vdev);
}
if ($devs) {
	if (ref($devs) eq 'ARRAY') {
		$cmd .= " ".join(" ", map { shell_quote($_) } @{$devs});
	} elsif ($devs ne "") {
		$cmd .= " ".shell_quote($devs);
	}
}
return $cmd;
}

sub get_pool_only_property_keys {
    my %keys = (
        'size' => 1, 'capacity' => 1, 'altroot' => 1, 'health' => 1,
        'guid' => 1, 'version' => 1, 'bootfs' => 1, 'delegation' => 1,
        'autoreplace' => 1, 'cachefile' => 1, 'failmode' => 1,
        'listsnapshots' => 1, 'autoexpand' => 1, 'dedupditto' => 1,
        'dedupratio' => 1, 'free' => 1, 'allocated' => 1,
        'ashift' => 1, 'comment' => 1, 'expandsize' => 1, 'freeing' => 1,
        'fragmentation' => 1, 'leaked' => 1,
    );
    return %keys;
}

sub ui_zpool_properties
{
my ($pool) = @_;
my %hash = zpool_get($pool, "all");

my @rows = ();
foreach $key (sort(keys %{$hash{$pool}}))
{
	my $label = h($key);
	# Link to details page only if the property is documented
	if (is_documented_property($key)) {
		$label = '<a href="property.cgi?pool='.u($pool).'&property='.u($key).'&xnavigation=1">'.h($key).'</a>';
	}
	push(@rows, [ $label, h($hash{$pool}{$key}{value}) ]);
}
ui_properties_columns("Pool Properties", \@rows);
return $hash{$pool};
}

# Read-only discovery. Supplying a pool name to zpool upgrade would modify it.
sub pool_upgrade_info {
    my ($pool, $props, $status) = @_;
    my $unknown = { message => 'Unable to determine pool upgrade status.' };
    return $unknown unless $props && $pool =~ /\A[A-Za-z][A-Za-z0-9_.-]*\z/;
    my $version = $props->{version}{value} // '';
    my @features = grep { /^feature@/ } keys %$props;
    my $flags = $version eq '5000' || ($version eq '-' && @features);
    return $unknown unless $flags || $version =~ /^[1-9]\d*$/;
    my $current = $flags ? 'v5000 (feature flags)' : "v$version";
    my $compat = $props->{compatibility}{value} // 'off';
    my $profile = $compat ne 'off' && $compat ne '-';
    my $latest = { message => "Pool already at $current. No upgrade available." };
    $unknown->{message} = "Pool at $current. Unable to determine upgrade availability.";
    return { message => "Pool at $current. Upgrades disabled by legacy compatibility." }
        if $compat eq 'legacy';
    return { message => "Pool at $current. Read-only pool." }
        if ($props->{readonly}{value} // '') eq 'on';
    return $unknown unless $status->{pool} eq $pool && ($status->{state} // '') =~ /^(ONLINE|DEGRADED)$/;
    my $recommended = ($status->{action} // '') =~ /\bzpool upgrade\b/;
    my @disabled = grep { $props->{$_}{value} eq 'disabled' } @features;
    return $latest if $flags && @features && !@disabled && !$recommended;

    # zpool status applies the configured compatibility profile. The global
    # upgrade listing can include features outside the profile.
    if ($flags && $profile) {
        return { message => "Pool at $current. No upgrade indicated for profile $compat." }
            unless $recommended;
        return { available => 1, message => "$current. Enable additional features for profile $compat." };
    }

    local $ENV{LC_ALL} = 'C';
    my $list = `zpool upgrade 2>/dev/null`;
    return $unknown if $? != 0 || !$list;
    if (!$flags) {
        my $target = $list =~ /supports ZFS pool feature flags/i ? 5000 :
                     $list =~ /(?:running|supports) ZFS pool version (\d+)/i ? $1 : undef;
        return $unknown unless defined $target;
        return $latest if $target == $version;
        return $unknown unless $target > $version && $list =~ /^\h*\Q$version\E\h+\Q$pool\E\h*$/m;
        return $unknown if $profile && !$recommended;
        my $label = $target == 5000 ? 'v5000 (feature flags)' : "v$target";
        return { available => 1, message => "$current to $label" };
    }

    my ($in_table, $selected, @pending);
    for my $line (split /\n/, $list) {
        if ($line =~ /^POOL\s+FEATURE\s*$/i) { $in_table = 1; next; }
        next unless $in_table;
        if ($line =~ /^(\S+)\s*$/) { $selected = $1 eq $pool; next; }
        # Features marked (*) require explicit opt-in and are not upgraded.
        next unless $selected && $line =~ /^\s+([a-zA-Z0-9_]+)\s*$/;
        my $name = $1;
        push @pending, $name if ($props->{'feature@'.$name}{value} // '') eq 'disabled';
    }
    return { available => 1, message => "$current. New features: ".join(', ', @pending) }
        if @pending;
    return $latest if !$recommended && ($in_table || $list =~ /all supported (?:and requested )?features enabled/i);
    return $unknown;
}

sub find_parent
{
my ($filesystem) = @_;
my %parent = ();
($parent{'pool'}) = split(/[@\/]/g, $filesystem);
$null = reverse $filesystem =~ /[@\/]/g;
$parent{'filesystem'} = substr $filesystem, 0, $-[0];
if (index($filesystem, '@') != -1) { (undef, $parent{'snapshot'}) = split(/@/, $filesystem); }
return %parent;
}

sub ui_zpool_list
{
my ($pool, $action, $output, $datasets)=@_;
my %zpool_info = list_zpools($pool);
my %zfs_info   = $datasets ? %$datasets : list_zfs($pool);
my %pool_details = get_pool_details($output);

if ($action eq undef) { $action = "status.cgi?pool="; }

# Define the new column headers
my @headers = ("Pool Name", "Size", "Allocated", "Free");
# Add other configured columns, but exclude the ones we are overriding
my @other_props = grep { $_ ne 'size' && $_ ne 'alloc' && $_ ne 'free' && $_ ne 'health' } split(/,/, $config{list_zpool});
push(@headers, @other_props);
print ui_columns_start(\@headers);

foreach my $key (sort(keys %zfs_info))
{
    next if !$zpool_info{$key}; # Skip if zpool data doesn't exist for this zfs entry

    # New logic for size, alloc, and free
    # Use native Perl functions to avoid external dependencies on bc/numfmt
    my $zfs_used_bytes = from_iec($zfs_info{$key}{'used'});
    my $zfs_avail_bytes = from_iec($zfs_info{$key}{'avail'});
    my $size_val = h(to_iec($zfs_used_bytes + $zfs_avail_bytes))."<br><small>(" . h($zpool_info{$key}{'size'}) . ")</small>";
    my $alloc_val = h($zfs_info{$key}{'used'})."<br><small>(" . h($zpool_info{$key}{'alloc'}) . ")</small>";
    my $free_val  = h($zfs_info{$key}{'avail'})."<br><small>(" . h($zpool_info{$key}{'free'}) . ")</small>";
    
    my $details = $pool_details{$key};
    my $health = $details->{health} || 'UNKNOWN';
    my $raid = $details->{raid} || 'BASIC';
    
    my $pool_href = $action.u($key);
    if ($pool_href !~ /(?:^|[?&])xnavigation=/) {
        $pool_href .= ($pool_href =~ /\?/) ? '&xnavigation=1' : '?xnavigation=1';
    }
    my $pool_col = "<a href='".$pool_href."'>".h($key)."</a><br><small>".h($raid)."-".h($health)."</small>";

    my @vals = ($pool_col, $size_val, $alloc_val, $free_val);
    # Add the other properties from zpool list
    foreach my $prop (@other_props) {
        push(@vals, h($zpool_info{$key}{$prop}));
    }

    print ui_columns_row(\@vals);
}
print ui_columns_end();
}

sub ui_zfs_list
{
my ($zfs, $action, $exclude, $datasets)=@_;
my %zfs = $datasets ? %$datasets : list_zfs($zfs);
if (scalar(keys %zfs) == 0 || (scalar(keys %zfs) == 1 && $exclude && exists($zfs{$exclude}))) {
	# Do not print the table if there is nothing to show (except the excluded parent)
	return;
}
if ($action eq undef) { $action = "status.cgi?zfs="; }
@props = split(/,/, $config{list_zfs});
print ui_columns_start([ "file system", @props ]);
foreach $key (sort(keys %zfs)) 
{
	next if ($exclude && $key eq $exclude);
	@vals = ();
	foreach $prop (@props) {
		my $val = $zfs{$key}{$prop};
		if ($prop eq 'mountpoint' && $val) {
			$val = "<a href='../filemin/index.cgi?path=".u($val)."&xnavigation=1'>".h($val)."</a>";
		} else {
			$val = h($val);
		}
		push(@vals, $val);
	}
    	my $zfs_href = $action.u($key);
    	if ($zfs_href !~ /(?:^|[?&])xnavigation=/) {
    		$zfs_href .= ($zfs_href =~ /\?/) ? '&xnavigation=1' : '?xnavigation=1';
    	}
    	print ui_columns_row(["<a href='".$zfs_href."'>".h($key)."</a>", @vals ]);
}
print ui_columns_end();
}

sub ui_zpool_status
#deprecated
{
my ($pool, $action) = @_;
if ($action eq undef) { $action = "status.cgi?pool="; }
my %zpool = list_zpools($pool);
print ui_columns_start([ "Pool Name", "Size", "Alloc", "Free", "Frag", "Cap", "Dedup", "Health"]);
}

sub ui_zfs_properties
{
my ($zfs)=@_;
my %hash = zfs_get($zfs, "all");

if (!$hash{$zfs}{'com.sun:auto-snapshot'}) { $hash{$zfs}{'com.sun:auto-snapshot'}{'value'} = '-'; }
my @rows = ();
foreach $key (sort(keys %{$hash{$zfs}}))
{
	my $label = h($key);
	my $raw_value = $hash{$zfs}{$key}{value};
	my $value = h($raw_value);
	if (is_documented_property($key))
	{
		$label = '<a href="property.cgi?zfs='.u($zfs).'&property='.u($key).'&xnavigation=1">'.h($key).'</a>';
		if ($key =~ 'origin') {
			$value = "<a href='status.cgi?snap=".u($raw_value)."&xnavigation=1'>".h($raw_value)."</a>";
		} elsif ($key =~ 'clones') {
			$row = "";
			@clones = split(',', $raw_value);
			foreach $clone (@clones) {
				next if ($clone eq '');
				$row .= "<a href='status.cgi?zfs=".u($clone)."&xnavigation=1'>".h($clone)."</a> ";
			}
			$value = $row || h($raw_value);
		}
	}
	push(@rows, [ $label, $value ]);
}
ui_properties_columns("Filesystem Properties", \@rows);
return %hash;
}

sub ui_properties_columns
{
	my ($title, $rows, $cols) = @_;
	my $total = scalar(@$rows);
	return if $total == 0;

	# Prepare cells for ui_grid_table
	my @cells;
	foreach my $row (@$rows) {
		my ($k, $v) = @{$row};
		my $k_wrap = $k;
		if ($k_wrap =~ /<a\b[^>]*>.*?<\/a>/) {
			$k_wrap =~ s{(<a\b[^>]*>)(.*?)(</a>)}{
				my ($pre, $text, $post) = ($1, $2, $3);
				$text =~ s/_/_<wbr>/g;
				$text =~ s/\@/\@<wbr>/g;
				$pre.$text.$post;
			}gse;
		} else {
			$k_wrap =~ s/_/_<wbr>/g;
			$k_wrap =~ s/\@/\@<wbr>/g;
		}

		my $cell_content = "<div style='border:1px solid #eee; border-radius:3px; padding:4px 6px; background:#fafafa; width:100%; box-sizing:border-box; height: 100%;'>".
						   "<div style='font-weight:600; word-break:break-all;'>".$k_wrap."</div>".
						   "<div style='word-break:break-all;'>".$v."</div>".
						   "</div>";
		push(@cells, $cell_content);
	}

	# Set number of columns
	if (!$cols) {
		$cols = 4;
	}

	print ui_grid_table(\@cells, $cols, 100, "cellpadding=5", undef, $title);
}

sub ui_list_snapshots
{
my ($zfs, $admin) = @_;
my $is_admin = (defined($admin) && $admin =~ /1/) ? 1 : 0;
my $can_admin = ($is_admin && has_acl_permission('usnap_destroy')) ? 1 : 0;
%snapshot = list_snapshots($zfs);
@props = split(/,/, $config{list_snap});
if ($can_admin) {
	print ui_form_start('cmd.cgi', 'post');
	print ui_csrf_hidden();
	print ui_hidden('cmd', 'multisnap');
	}
print ui_columns_start([ "snapshot", @props ]);
my $num = 0;
foreach $key (sort(keys %snapshot))
{
	@vals = ();
	foreach $prop (@props) { push (@vals, h($snapshot{$key}{$prop})); }
	my $snap_name = $snapshot{$key}{name};
	my $snap_link = "<a href='status.cgi?snap=".u($snap_name)."&xnavigation=1'>".h($snap_name)."</a>";
	if ($can_admin) {
		print ui_columns_row([ui_checkbox("select", $snap_name.";", $snap_link), @vals ]);
		$num ++;
	} else {
		print ui_columns_row([ $snap_link, @vals ]);
	}
}
print ui_columns_end();
if ($can_admin) { print select_all_link('select', '', "Select All"), " | ", select_invert_link('select', '', "Invert Selection") }
if ($can_admin && ($config{'snap_destroy'} =~ /1/)) { print " | ".ui_submit("Destroy selected snapshots"); }
if ($can_admin) { print ui_form_end(); }

}

sub ui_create_snapshot
{
my ($zfs) = @_;
return '' unless $config{'snap_properties'} eq '1' && has_acl_permission('uzfs_properties');
$rv = ui_form_start('cmd.cgi', 'post')."\n";
$rv .= ui_csrf_hidden()."\n";
$rv .= "Create new snapshot based on filesystem: ".h($zfs)."<br />\n";
my $date = strftime "zfs_manager_%Y-%m-%d-%H%M", localtime;
$rv .= h($zfs)."@ ".ui_textbox('snap', $date, 28)."\n";
$rv .= ui_hidden('zfs', $zfs)."\n";
$rv .= ui_hidden('cmd', "snapshot")."\n";
$rv .= ui_submit("Create");
$rv .= ui_form_end();
return $rv;
}

sub ui_cmd
{
my ($message, $cmd, $timeout) = @_;
return error("No command configured") unless defined $cmd && length $cmd;
my $msg_html = h($message);
my $cmd_html = h($cmd);
print "$text{'cmd_'.$in{'cmd'}} $msg_html $text{'cmd_with'}<br />\n";
print "<i># ".$cmd_html."</i><br /><br />\n";
if (!$in{'confirm'}) {
	print ui_form_start('cmd.cgi', 'post');
	print ui_csrf_hidden();
	foreach $key (keys %in) {
		next if ($key eq 'csrf_token');
		print ui_hidden($key, $in{$key});
	}
	print ui_hidden('confirm', 'yes');
	print "<h3>Would you like to continue?</h3>\n";
	print ui_submit("yes")."<br />";
	print ui_form_end();
	print "<br />";
	return undef;
} else {
	my @result;
	my $exit = 0;
	my $timed_out = 0;
	my $success = 0;
	if ($timeout) {
		($exit, $timed_out, @result) = run_cmd_with_timeout($cmd, $timeout);
	} else {
		@result = (`$cmd 2>&1`);
		$exit = $?;
	}
	if ($timed_out) {
		print "<b>error: </b>Command timed out after ${timeout}s.<br />\n";
		foreach $key (@result) { print h($key)."<br />\n"; }
	} elsif ($exit == 0) {
		foreach my $line (@result) { print h($line)."<br />\n"; }
		print "Success! <br />\n";
		$success = 1;
	} else	{
		my $err = $result[0] || "Command failed.";
		print "<b>error: </b>".h($err)."<br />\n";
		foreach $key (@result[1..$#result]) { print h($key)."<br />\n"; }
	}
	print "<br />";
	return $success;
}
}

sub run_cmd_with_timeout
{
my ($cmd, $timeout) = @_;
$timeout ||= 30;
my $pid = open(my $fh, "-|");
if (!defined $pid) {
	return (1, 0, "Failed to fork command.");
}
if ($pid == 0) {
	setpgrp(0, 0);
	exec($cmd." 2>&1");
	exit 127;
}
my $output = "";
my $timed_out = 0;
my $start = time;
my $sel = IO::Select->new($fh);
while (1) {
	my $elapsed = time - $start;
	last if $elapsed >= $timeout;
	my $remaining = $timeout - $elapsed;
	my @ready = $sel->can_read($remaining);
	last unless @ready;
	my $buf = "";
	my $read = sysread($fh, $buf, 4096);
	if (!defined $read) { next; }
	if ($read == 0) { last; }
	$output .= $buf;
}
if ((time - $start) >= $timeout) {
	$timed_out = 1;
	kill 'TERM', -$pid;
	sleep 1;
	kill 'KILL', -$pid;
}
my $tries = 0;
while (waitpid($pid, WNOHANG) == 0 && $tries < 5) {
	sleep 1;
	$tries++;
}
my $exit = $? >> 8;
my @lines = split(/\n/, $output);
return ($exit, $timed_out, @lines);
}

sub ui_cmd_old
{
my ($message, $cmd) = @_;
$rv = "Attempting to $message with command... <br />\n";
$rv .= "<i># ".$cmd."</i><br /><br />\n";
if (!$in{'confirm'}) {
        $rv .= ui_form_start('cmd.cgi', 'post');
        $rv .= ui_csrf_hidden();
        foreach $key (keys %in) {
                        next if ($key eq 'csrf_token');
                        $rv .= ui_hidden($key, $in{$key});
        }
        $rv .= "<h3>Would you like to continue?</h3>\n";
        $rv .= ui_submit("yes", "confirm", 0)."<br />";
        $rv .= ui_form_end();
} else {
        @result = (`$cmd 2>&1`);
        if (!$result[0])
        {
                $rv .= "Success! <br />\n";
        } else  {
        $rv .= "<b>error: </b>".$result[0]."<br />\n";
        foreach $key (@result[1..@result]) {
                $rv .= $key."<br />\n";
        }
        }
}

return $rv;
}



sub ui_popup_link
#deprecated
{
my ($name, $url)=@_;
my $url_js = js_escape($url);
my $url_html = h($url);
my $name_html = h($name);
return "<a onClick=\"window.open('$url_js', 'cmd', 'toolbar=no,menubar=no,scrollbars=yes,width=600,height=400,resizable=yes'); return false\" href='$url_html'>$name_html</a>";
}

sub test_function
{

}

my %glabel_cache;
my %glabel_reverse_cache;
my $glabel_cached = 0;
my %gpt_label_cache;
my $gpt_label_cached = 0;

sub resolve_glabel
{
    my ($dev) = @_;
    return $dev unless ($^O eq 'freebsd');
    $dev =~ s{^/dev/}{};
    
    if (!$glabel_cached) {
        my $out = `glabel status 2>/dev/null`;
        foreach my $line (split(/\n/, $out)) {
            if ($line =~ /^\s*(\S+)\s+\S+\s+(\S+)/) {
                my $label = $1;
                my $provider = $2;
                $provider =~ s{^/dev/}{};
                $glabel_cache{$label} = $provider;
                $glabel_reverse_cache{$provider} ||= $label;
                my $provider_base = $provider;
                $provider_base =~ s{^.*/}{};
                $glabel_reverse_cache{$provider_base} ||= $label if ($provider_base ne $provider);
            }
        }
        $glabel_cached = 1;
    }
    return $glabel_cache{$dev} || $dev;
}

sub is_vdev_group {
    my ($name) = @_;
    return $name =~ /^(?:logs|cache|spares|special|dedup|(?:mirror|raidz[123]?|draid[\d:a-z]*|spare|replacing|indirect)-\d+)$/i;
}

sub disk_paths {
    my ($dev) = @_;
    return unless defined $dev && length $dev && !is_vdev_group($dev);
    my $path = resolve_glabel($dev);
    $path = "/dev/$path" unless $path =~ m{^/};
    return unless $path =~ m{^/dev/};
    if ($^O eq 'linux') {
        if ($dev !~ m{/} && !-e $path) {
            foreach my $dir (qw(by-id by-path by-partuuid by-uuid)) {
                next unless -e "/dev/disk/$dir/$dev";
                $path = "/dev/disk/$dir/$dev";
                last;
            }
        }
        $path = abs_path($path) || $path if -l $path;
    }
    my $disk = $path;
    $disk =~ s{^(/dev/(?:[a-z]+\d+|nvme\d+n\d+))[ps]\d+[a-h]?$}{$1};
    $disk =~ s{^(/dev/(?:sd|vd|xvd|hd)[a-z]+)\d+$}{$1} if $^O eq 'linux';
    return ($path, $disk);
}

sub get_disk_label
{
my ($dev, $dev_path) = @_;
return "-" if (!defined($dev) || $dev eq "");
return "-" if is_vdev_group($dev);

my $label = "-";

if ($^O eq 'linux') {
    my $cmd = "lsblk -P -no PARTLABEL,LABEL ".shell_quote($dev_path)." 2>/dev/null";
    my $out = `$cmd`;
    if ($out =~ /PARTLABEL="([^"]*)"/ && defined $1 && $1 ne '') {
        $label = $1;
    } elsif ($out =~ /\bLABEL="([^"]+)"/) {
        $label = $1;
    }
}
elsif ($^O eq 'freebsd') {
    my $provider = $dev_path;
    $provider =~ s{^/dev/}{};

    if ($dev =~ m{^/dev/gpt/([^/]+)$}) {
        $label = $1;
    } elsif ($dev =~ m{^gpt/([^/]+)$}) {
        $label = $1;
    } elsif ($provider =~ m{^gpt/([^/]+)$}) {
        $label = $1;
    }

    if (($label eq '-' || $label eq '') && !$gpt_label_cached) {
        if (opendir(my $dh, "/dev/gpt")) {
            while (my $entry = readdir($dh)) {
                next if ($entry =~ /^\./);
                my $path = "/dev/gpt/$entry";
                my $target = readlink($path);
                next if (!defined $target || $target eq '');
                $target =~ s{\\}{/}g;
                $target =~ s{^.*/}{};
                next if ($target eq '');
                $gpt_label_cache{$target} ||= $entry;
            }
            closedir($dh);
        }
        $gpt_label_cached = 1;
    }

    if (($label eq '-' || $label eq '') && $gpt_label_cache{$provider}) {
        $label = $gpt_label_cache{$provider};
    }

    if ($label eq '-' || $label eq '') {
        my ($base, $idx);
        if ($provider =~ /^(nvme\d+n\d+)p(\d+)$/) {
            ($base, $idx) = ($1, int($2));
        } elsif ($provider =~ /^([a-z]+\d+)[ps](\d+)$/) {
            ($base, $idx) = ($1, int($2));
        }
        if ($base && defined $idx) {
            my $ds = get_disk_structure($base);
            if ($ds && $ds->{'entries'}) {
                foreach my $entry (@{$ds->{'entries'}}) {
                    next unless ($entry->{'type'} eq 'partition' && $entry->{'index'} == $idx);
                    if ($entry->{'label'} && $entry->{'label'} ne '(null)') {
                        $label = $entry->{'label'};
                    }
                    last;
                }
            }
        }
    }

    if (($label eq '-' || $label eq '') && $glabel_reverse_cache{$provider}) {
        my $raw_label = $glabel_reverse_cache{$provider};
        $raw_label =~ s{^gpt/}{};
        $label = $raw_label if ($raw_label ne '');
    }
}

$label = "-" if (!defined($label) || $label eq '');
return $label;
}

sub disk_smart_output {
    my ($disk, $cache) = @_;
    return $cache->{$disk} if exists $cache->{$disk};
    my $cmd = "smartctl -i -A -H ".shell_quote($disk)." 2>/dev/null";
    return $cache->{$disk} = `$cmd`;
}

sub smart_temperature {
    my ($out) = @_;
    return "$1 C" if $out =~ /^\s*(?:Current Drive Temperature|Temperature):\s*(-?\d+)\s+(?:Celsius|C)\b/im;
    for my $attribute (194, 190) {
        return "$1 C" if $out =~ /^\h*$attribute\h+(?:\S+\h+){8}(-?\d+)\b/m;
    }
    return '-';
}

sub smart_health {
    my ($out) = @_;
    return 'FAILED' if $out =~ /(?:test result|Health Status):\s+FAILED/i;
    return 'PASSED' if $out =~ /(?:test result|Health Status):\s+(?:PASSED|OK)\b/i;
    return 'Unknown';
}

sub smart_limits {
    my ($warn, $crit) = @config{qw(smart_warn smart_critical)};
    return (45, 55) unless defined $warn && defined $crit && $warn =~ /^\d{1,3}$/ &&
        $crit =~ /^\d{1,3}$/ && $warn > 0 && $crit > $warn;
    return ($warn, $crit);
}

sub smart_level {
    my ($temp, $health) = @_;
    return 'FAILED' if $health eq 'FAILED';
    return 'UNKNOWN' unless $temp =~ /^(-?\d+)\s*C$/;
    my $c = $1;
    my ($warn, $crit) = smart_limits();
    return $c >= $crit ? 'CRITICAL' : $c >= $warn ? 'WARNING' : 'OK';
}

sub ui_disk_temperature {
    my ($temp) = @_;
    my $level = smart_level($temp, '');
    return 'Unavailable' if $level eq 'UNKNOWN';
    return h($temp) if $level eq 'OK';
    my $color = $level eq 'CRITICAL' ? '#a31919' : '#884800';
    return "<strong style='background:#fff3dc;color:$color;padding:2px 5px'>".h($temp)." $level</strong>";
}

sub get_smart_status
{
my ($dev_path, $cache) = @_;
return "" unless defined $dev_path && $dev_path ne '-' && -e $dev_path;
my $health = smart_health(disk_smart_output($dev_path, $cache));
if ($health eq 'PASSED') {
    return "<font color='green'>PASSED</font>";
} elsif ($health eq 'FAILED') {
    return "<font color='red'>FAILED</font>";
}
return "Unknown";
}

sub get_disk_details
{
my ($dev, $cache) = @_;
my ($dev_path, $parent_disk) = disk_paths($dev);
return ("-", "-", "-", "-", "-", "-") unless defined $dev_path;
my $label = get_disk_label($dev, $dev_path);
return ("-", "-", "-", "-", $label, "-") if $parent_disk =~ m{^/dev/(?:gpt|gptid|label)/} || !-e $parent_disk;

my $model = "-";
my $serial = "-";
my $temp = "-";
my $size = "-";
my $smart = disk_smart_output($parent_disk, $cache);

if ($^O eq 'linux') {
    my $cmd = "lsblk -P -dno MODEL,SERIAL ".shell_quote($parent_disk)." 2>/dev/null";
    my $out = `$cmd`;
    chomp $out;
    ($model, $serial) = $out =~ /MODEL="([^"]*)"\s+SERIAL="([^"]*)"/;
    if (!$model) {
         my $info = $smart;
         if ($info =~ /Device Model:\s+(.*)/) { $model = $1; }
         elsif ($info =~ /Model Number:\s+(.*)/) { $model = $1; }
         if ($info =~ /Serial Number:\s+(.*)/) { $serial = $1; }
    }
    my $size_cmd = "lsblk -dno SIZE ".shell_quote($dev_path)." 2>/dev/null";
    my $size_out = `$size_cmd`;
    chomp $size_out;
    if ($size_out) { $size = $size_out; }
} elsif ($^O eq 'freebsd') {
    if ($smart =~ /Device Model:\s+(.*)/) { $model = $1; }
    elsif ($smart =~ /Model Number:\s+(.*)/) { $model = $1; }
    if ($smart =~ /Serial Number:\s+(.*)/) { $serial = $1; }
    if ($model eq "-" && $serial eq "-") {
        # Fallback to diskinfo if smartctl fails
        my $diskinfo_cmd = "diskinfo -v ".shell_quote($parent_disk)." 2>/dev/null";
        my $diskinfo = `$diskinfo_cmd`;
        if ($diskinfo =~ /^\s+(.*?)\s+# Disk descr\./m) { $model = $1; }
        if ($diskinfo =~ /^\s+(.*?)\s+# Disk ident\./m) { $serial = $1; }
    }
    my $diskinfo_cmd2 = "diskinfo -v ".shell_quote($dev_path)." 2>/dev/null";
    my $diskinfo = `$diskinfo_cmd2`;
    if ($diskinfo =~ /^\s+(\d+)\s+# mediasize in bytes/m) {
        $size = to_iec($1);
    }
}

$temp = smart_temperature($smart);

$model ||= "-";
$serial ||= "-";
$temp ||= "-";
$size ||= "-";
$label ||= "-";
return ($model, $serial, $temp, $size, $label, $parent_disk);
}

sub get_type_description {
    my ($type) = @_;
    my %type_map = (
        'freebsd'         => 'FreeBSD',
        'freebsd-ufs'     => 'FreeBSD UFS',
        'freebsd-swap'    => 'FreeBSD Swap',
        'freebsd-vinum'   => 'FreeBSD Vinum',
        'freebsd-zfs'     => 'FreeBSD ZFS',
        'freebsd-boot'    => 'FreeBSD Boot',
        'efi'             => 'EFI System',
        'bios-boot'       => 'BIOS Boot',
        'ms-basic-data'   => 'Microsoft Basic Data',
        'ms-reserved'     => 'Microsoft Reserved',
        'ms-recovery'     => 'Microsoft Recovery',
        'apple-ufs'       => 'Apple UFS',
        'apple-hfs'       => 'Apple HFS',
        'apple-boot'      => 'Apple Boot',
        'apple-raid'      => 'Apple RAID',
        'apple-label'     => 'Apple Label',
        'linux-data'      => 'Linux Data',
        'linux-swap'      => 'Linux Swap',
        'linux-lvm'       => 'Linux LVM',
        'linux-raid'      => 'Linux RAID',
    );
    return $type_map{$type} || $type;
}

sub get_disk_structure {
    my ($device) = @_;
    my $result = { 'entries' => [], 'partitions' => {} };
    my $cmd = "gpart show -l ".shell_quote($device)." 2>&1";
    my $out = backquote_command($cmd);
    if ($out =~ /=>\s+(\d+)\s+(\d+)\s+(\S+)\s+(\S+)\s+\(([^)]+)\)/) {
        my $start_block = $1;
        my $size_blocks = $2;
        $result->{'total_blocks'} = $start_block + $size_blocks;
        $result->{'device_name'}  = $3;
        $result->{'scheme'}       = $4;
        $result->{'size_human'}   = $5;
    }
    foreach my $line (split(/\n/, $out)) {
        if ($line =~ /^\s+(\d+)\s+(\d+)\s+-\s+free\s+-\s+\(([^)]+)\)/) {
            push @{$result->{'entries'}}, {
                'start'      => $1,
                'size'       => $2,
                'size_human' => $3,
                'type'       => 'free'
            };
            next;
        }
        if ($line =~ /^\s+(\d+)\s+(\d+)\s+(\d+)\s+(\S+)(?:\s+\[[^\]]+\])?\s+\(([^)]+)\)/) {
            push @{$result->{'entries'}}, {
                'start'      => $1,
                'size'       => $2,
                'index'      => $3,
                'label'      => $4,
                'size_human' => $5,
                'type'       => 'partition'
            };
        }
    }
    my $list_out = backquote_command("gpart list ".shell_quote($device)." 2>&1");
    my (%parts, $current_idx);
    foreach my $line (split(/\n/, $list_out)) {
        if ($line =~ /^\s*(?:\d+\.\s*)?Name:\s*(\S+)/i) {
            my $name = $1;
            if ($name =~ /[ps](\d+)$/) {
                $current_idx = int($1);
                $parts{$current_idx} ||= { name => $name };
            } else {
                undef $current_idx;
            }
        }
        elsif (defined $current_idx && $line =~ /^\s*label:\s*(\S+)/i) {
            $parts{$current_idx}->{'label'} = $1;
        }
        elsif (defined $current_idx && $line =~ /^\s*type:\s*(\S+)/i) {
            $parts{$current_idx}->{'type'} = $1;
        }
        elsif (defined $current_idx && $line =~ /^\s*rawtype:\s*(\S+)/i) {
            $parts{$current_idx}->{'rawtype'} = $1;
        }
        elsif (defined $current_idx && $line =~ /^\s*length:\s*(\d+)/i) {
            $parts{$current_idx}->{'length'} = $1;
        }
        elsif (defined $current_idx && $line =~ /^\s*offset:\s*(\d+)/i) {
            $parts{$current_idx}->{'offset'} = $1;
        }
        elsif ($line =~ /Sectorsize:\s*(\d+)/i) {
            $result->{'sectorsize'} = int($1);
        }
        elsif ($line =~ /Mediasize:\s*(\d+)/i) {
            $result->{'mediasize'} = int($1);
        }
    }
    $result->{'partitions'} = \%parts;
    foreach my $entry (@{$result->{'entries'}}) {
        next unless ($entry->{'type'} eq 'partition' && $entry->{'index'});
        my $idx = $entry->{'index'};
        if ($parts{$idx}) {
            if ($parts{$idx}->{'label'} && $parts{$idx}->{'label'} ne '(null)') {
                $entry->{'label'} = $parts{$idx}->{'label'};
            }
            $entry->{'part_type'} = $parts{$idx}->{'type'} || $parts{$idx}->{'rawtype'} || $entry->{'part_type'};
            $entry->{'rawtype'} = $parts{$idx}->{'rawtype'} if ($parts{$idx}->{'rawtype'});
        }
    }
    return $result;
}

sub get_disk_sectorsize {
    my ($device) = @_;
    my $dev = $device; $dev =~ s{^/dev/}{};
    my $outv = backquote_command("diskinfo -v ".shell_quote($dev)." 2>/dev/null");
    if ($outv =~ /sectorsize:\s*(\d+)/i) {
        return int($1);
    }
    my $out = backquote_command("diskinfo ".shell_quote($dev)." 2>/dev/null");
    if ($out =~ /^\S+\s+(\d+)\s+\d+/) {
        return int($1);
    }
    my $base = $dev;
    my $ds = get_disk_structure($base);
    if ($ds && $ds->{'sectorsize'}) { return int($ds->{'sectorsize'}); }
    return undef;
}

sub base_disk_device {
    my ($device) = @_;
    return undef unless $device;
    my $d = $device;
    $d =~ s{^/dev/}{};
    $d =~ s{(p|s)\d+.*$}{};
    return "/dev/$d";
}

sub build_zfs_devices_cache {
    my %pools;
    my %devices;
    my $out = backquote_command("zpool status -P 2>/dev/null");
    if ($out !~ /^\s*pool:/m) {
        $out = backquote_command("zpool status 2>&1");
    }
    my ($current_pool, $in_config, $current_vdev_type, $current_vdev_group, 
        $is_mirrored, $is_raidz, $raidz_level, $is_single, $is_striped, $vdev_count);
    $current_vdev_type = 'data';
    foreach my $line (split(/\n/, $out)) {
        if ($line =~ /^\s*pool:\s+(\S+)/) {
            $current_pool = $1;
            $pools{$current_pool} = 1;
            $in_config = 0;
            $current_vdev_type = 'data';
        }
        elsif ($line =~ /^\s*config:/) {
            $in_config = 1;
            $current_vdev_group = undef;
            $is_mirrored = 0;
            $is_raidz = 0;
            $raidz_level = 0;
            $is_single = 0;
            $is_striped = 0;
            $vdev_count = 0;
        }
        elsif ($in_config and $line =~ /^\s+logs/) {
            $current_vdev_type = 'log';
            $current_vdev_group = undef;
        }
        elsif ($in_config and $line =~ /^\s+cache/) {
            $current_vdev_type = 'cache';
            $current_vdev_group = undef;
        }
        elsif ($in_config and $line =~ /^\s+spares/) {
            $current_vdev_type = 'spare';
            $current_vdev_group = undef;
        }
        elsif ($in_config and $line =~ /^\s+mirror-(\d+)/) {
            $current_vdev_group = "mirror-$1";
            $is_mirrored = 1;
            $is_raidz = 0;
            $is_single = 0;
            $is_striped = 0;
            $vdev_count = 0;
        }
        elsif ($in_config and $line =~ /^\s+raidz(\d+)?-(\d+)/) {
            $current_vdev_group = "raidz" . ($1 || "1") . "-$2";
            $is_mirrored = 0;
            $is_raidz = 1;
            $raidz_level = $1 || 1;
            $is_single = 0;
            $is_striped = 0;
            $vdev_count = 0;
        }
        elsif ($in_config and $line =~ /^\s+(\S+)\s+(\S+)/) {
            my $device = $1;
            my $state  = $2;
            next if ($device eq $current_pool or $device =~ /^mirror-/ or $device =~ /^raidz\d*-/);
            if ($current_vdev_group) { $vdev_count++; }
            else { $is_single = 1; }
            my $device_id = $device;
            $device_id = $1 if ($device =~ /^gpt\/(.*)/);
            my $canon = _canon_device_path($device);
            next if (!$canon);
            my $key = lc($canon);
            $devices{$key} = {
                'pool'        => $current_pool,
                'vdev_type'   => $current_vdev_type,
                'is_mirrored' => $is_mirrored,
                'is_raidz'    => $is_raidz,
                'raidz_level' => $raidz_level,
                'is_single'   => $is_single,
                'is_striped'  => $is_striped,
                'vdev_group'  => $current_vdev_group,
                'vdev_count'  => $vdev_count
            };
        }
    }
    return (\%pools, \%devices);
}

sub _canon_device_path {
    my ($id) = @_;
    return undef if (!defined $id || $id eq '');
    my $path = $id;
    if ($path !~ m{^/dev/} && -e "/dev/$path") {
        $path = "/dev/$path";
    }
    return undef if ($path !~ m{^/dev/} || !-e $path);
    my $canon = abs_path($path);
    return $canon || $path;
}

sub _possible_partition_ids {
    my ($base_device, $scheme, $part_num, $part_name, $part_label) = @_;
    my @ids;
    if (defined $base_device && defined $part_num && length($base_device)) {
        my $sep = ($scheme && $scheme eq 'GPT') ? 'p' : 's';
        my $device_path = "/dev/$base_device" . $sep . $part_num;
        push(@ids, $device_path);
        (my $short = $device_path) =~ s/^\/dev\///;
        push(@ids, $short);
    }
    if ($part_name && $part_name ne '-') {
        my $is_dev_name = ($part_name =~ /^(?:ada|da|nvd|vtbd|mmcsd|nvme\d+n\d+)p?\d+$/i);
        if (!$is_dev_name || ($expected_name && lc($part_name) eq lc($expected_name))) {
            push(@ids, $part_name, "/dev/$part_name");
        }
    }
    if (defined $part_label && $part_label ne '-' && $part_label ne '(null)') {
        my $is_dev_label = ($part_label =~ /^(?:ada|da|nvd|vtbd|mmcsd|nvme\d+n\d+)p?\d+$/i);
        my $expected_name;
        if (defined $base_device && defined $part_num && length($base_device)) {
            my $sep = ($scheme && $scheme eq 'GPT') ? 'p' : 's';
            $expected_name = lc($base_device . $sep . $part_num);
        }
        my $part_name_lc = $part_name ? lc($part_name) : undef;
        if (!$is_dev_label || ($part_name_lc && lc($part_label) eq $part_name_lc) ||
            ($expected_name && lc($part_label) eq $expected_name)) {
            push(@ids, $part_label, "gpt/$part_label", "/dev/gpt/$part_label",
                  lc($part_label), "gpt/".lc($part_label), "/dev/gpt/".lc($part_label));
            if ($part_label =~ /^(sLOG\w+)$/) {
                push(@ids, $1, "gpt/$1", "/dev/gpt/$1");
            }
        }
    }
    return @ids;
}

sub _find_in_zfs {
    my ($zfs_devices, @ids) = @_;
    foreach my $id (@ids) {
        my $canon = _canon_device_path($id);
        next if (!$canon);
        my $nid = lc($canon);
        if ($zfs_devices->{$nid}) { return $zfs_devices->{$nid}; }
    }
    return undef;
}

our %_pool_guid_map;
our $pool_guid_loaded = 0;
sub imported_pools_by_guid {
    if ($pool_guid_loaded) { return %_pool_guid_map; }
    my $out = backquote_command("zpool list -H -o name,guid 2>/dev/null");
    foreach my $line (split(/\n/, $out)) {
        $line =~ s/^\s+|\s+$//g;
        next if (!$line);
        my ($name, $guid) = split(/\s+/, $line, 2);
        next if (!$name || !$guid);
        $guid =~ s/\s+//g;
        $_pool_guid_map{$guid} = $name;
        if ($guid =~ /^0x[0-9a-f]+$/i) {
            eval {
                require Math::BigInt;
                my $bi = Math::BigInt->from_hex($guid);
                $_pool_guid_map{$bi->bstr()} = $name if $bi;
            };
        }
    }
    $pool_guid_loaded = 1;
    return %_pool_guid_map;
}


our %_zdb_label_cache;
sub zdb_label_info {
    my ($dev) = @_;
    return $zdb_label_cache{$dev} if (exists $zdb_label_cache{$dev});
    my $out = backquote_command("zdb -l ".shell_quote($dev)." 2>/dev/null");
    if ($out =~ /pool_guid:\s+(\d+)/) {
        my $guid = $1;
        my ($name) = $out =~ /name:\s+'([^']+)'/;
        my $info = { guid => $guid, name => $name };
        $zdb_label_cache{$dev} = $info;
        return $info;
    }
    $zdb_label_cache{$dev} = undef;
    return undef;
}

sub _zfs_usage_role_from_zdev {
    my ($zdev) = @_;
    my $inzfs_txt   = $text{'disk_inzfs'} || 'In ZFS pool';
    my $z_mirror    = $text{'disk_zfs_mirror'} || 'ZFS Mirror';
    my $z_stripe    = $text{'disk_zfs_stripe'} || 'ZFS Stripe';
    my $z_single    = $text{'disk_zfs_single'} || 'ZFS Data';
    my $z_data      = $text{'disk_zfs_data'} || 'ZFS Data';
    my $z_log       = $text{'disk_zfs_log'} || 'ZFS Log';
    my $z_cache     = $text{'disk_zfs_cache'} || 'ZFS Cache';
    my $z_spare     = $text{'disk_zfs_spare'} || 'ZFS Spare';

    my $usage  = $inzfs_txt . ' ' . $zdev->{'pool'};
    my $role   = $z_data;
    my $vt  = $zdev->{'vdev_type'};
    my $cnt = $zdev->{'vdev_count'} || 0;
    if ($vt eq 'log') { $role = $z_log; }
    elsif ($vt eq 'cache') { $role = $z_cache; }
    elsif ($vt eq 'spare') { $role = $z_spare; }
    elsif ($zdev->{'is_mirrored'}) {
        $role = $z_mirror;
        $role .= " ($cnt in group)" if $cnt;
    }
    elsif ($zdev->{'is_raidz'}) {
        my $lvl = $zdev->{'raidz_level'} || 1;
        $role = 'RAID-Z' . $lvl;
        $role .= " ($cnt in group)" if $cnt;
    }
    elsif ($zdev->{'is_striped'}) {
        $role = $z_stripe;
        $role .= " ($cnt in group)" if $cnt;
    }
    elsif ($zdev->{'is_single'}) { $role = $z_single; }
    return ($usage, $role);
}

sub classify_partition_row {
    my (%args) = @_;
    my $ids = [ _possible_partition_ids(@args{qw/base_device scheme part_num part_name part_label/}) ];
    my $zdev = _find_in_zfs($args{'zfs_devices'}, @$ids);

    my $type_desc = $args{'entry_part_type'};
    if (!defined $type_desc || $type_desc eq '-' || $type_desc eq 'unknown') {
    }
    if (defined $type_desc && defined $args{'part_label'}) {
        my $pl = $args{'part_label'};
        if ($type_desc =~ m{^(?:/dev/)?gpt(?:id)?/\Q$pl\E$}i) {
            undef $type_desc;
        }
    }

    my ($format, $usage, $role) = ('-', $text{'part_nouse'} || 'Unused', '-');
    my $raw = lc($args{'entry_rawtype'} || '');
    my $t   = lc($type_desc || '');
    my $is_zfs_type = ($raw eq '516e7cba-6ecf-11d6-8ff8-00022d09712b' ||
                       $t =~ /zfs/ || ($args{'entry_part_type'}||'') =~ /zfs/i);

    if ($is_zfs_type && has_command('zdb')) {
        my $dev_path;
        if ($args{'part_name'}) {
            $dev_path = "/dev/".$args{'part_name'};
        } elsif ($args{'base_device'} && defined $args{'part_num'}) {
            my $sep = ($args{'scheme'} && $args{'scheme'} eq 'GPT') ? 'p' : 's';
            $dev_path = "/dev/".$args{'base_device'}.$sep.$args{'part_num'};
        }
        my $canon = $dev_path ? _canon_device_path($dev_path) : undef;
        if ($canon) {
            my $info = zdb_label_info($canon);
            if ($info && $info->{'guid'}) {
                my %guid_map = imported_pools_by_guid();
                my $pool_name = $guid_map{$info->{'guid'}};
                $format = ($^O eq 'linux') ? 'ZFS' : 'FreeBSD ZFS';
                my $z_data = $text{'disk_zfs_data'} || 'ZFS Data';
                if ($pool_name) {
                    my $inzfs_txt = $text{'disk_inzfs'} || 'In ZFS pool';
                    $usage = $inzfs_txt.' '.$pool_name;
                    $role = $z_data;
                    if ($zdev && $zdev->{'pool'} eq $pool_name) {
                        (undef, $role) = _zfs_usage_role_from_zdev($zdev);
                    }
                } else {
                    my $label = $info->{'name'} || 'unknown';
                    $usage = "ZFS label $label is inactive, former member of pool $label";
                    $role = $z_data;
                }
                return ($format, $usage, $role);
            }
        }
    }
    my %boot_guid = map { $_ => 1 } qw(
        c12a7328-f81f-11d2-ba4b-00a0c93ec93b
        21686148-6449-6e6f-744e-656564454649
        83bd6b9d-7f41-11dc-be0b-001560b84f0f
        49f48d5a-b10e-11dc-b99b-0019d1879648
        824cc7a0-36a8-11e3-890a-952519ad3f61
        426f6f74-0000-11aa-aa11-00306543ecac
    );
    my %boot_mbr = map { $_ => 1 } qw( 0xef 0xa0 0xa5 0xa6 0xa9 0xab );
    my $is_boot_type = ($t =~ /\b(efi|bios-?boot|freebsd-boot|netbsd-boot|openbsd-boot|apple-boot)\b/);
    my $is_boot_raw  = ($raw && ($boot_guid{$raw} || $boot_mbr{$raw}));
    if ($is_boot_type || $is_boot_raw) {
        my $fmt = ($t =~ /efi/ || $raw eq 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b' || lc($raw) eq '0xef') ? get_type_description('efi') : get_type_description('freebsd-boot');
        my $boot_txt = $text{'disk_boot'} || 'Boot partition';
        my $role_txt = $text{'disk_boot_role'} || 'Booting system';
        return ($fmt, $boot_txt, $role_txt);
    }
    if ((!$args{'entry_part_type'} || $args{'entry_part_type'} eq '-' || $args{'entry_part_type'} eq 'unknown') && ($args{'part_num'}||'') eq '1') {
        my $sb = $args{'size_blocks'} || 0;
        if ($sb > 0) {
            my $base = base_disk_device('/dev/' . ($args{'base_device'}||''));
            my $ss = get_disk_sectorsize($base) || 512;
            my $bytes = $sb * $ss;
            if ($bytes <= 2*1024*1024) {
                return (get_type_description('freebsd-boot'), $text{'disk_boot'} || 'Boot partition', $text{'disk_boot_role'} || 'Booting system');
            }
        } elsif ($args{'size_human'} && $args{'size_human'} =~ /^(?:512k|1m|1\.0m)$/i) {
            return (get_type_description('freebsd-boot'), $text{'disk_boot'} || 'Boot partition', $text{'disk_boot_role'} || 'Booting system');
        }
    }
    if ($zdev) {
        $format = ($^O eq 'linux') ? 'ZFS' : 'FreeBSD ZFS';
        ($usage, $role) = _zfs_usage_role_from_zdev($zdev);
        return ($format, $usage, $role);
    }

    if (defined $type_desc && $type_desc =~ /(?:freebsd|linux)-swap|^swap$/i) {
        $format = 'Swap';
        $usage = $text{'disk_swap'} || 'Swap device';
        $role = $text{'disk_swap_role'} || 'Swap memory';
    }
    elsif (defined $type_desc && $type_desc =~ /^zfs_member$/i) { $format = ($^O eq 'linux') ? 'ZFS' : 'FreeBSD ZFS'; }
    elsif (defined $type_desc && $type_desc =~ /^ext[234]$/i) { $format = uc($type_desc); }
    elsif (defined $type_desc && $type_desc =~ /^xfs$/i) { $format = 'XFS'; }
    elsif (defined $type_desc && $type_desc =~ /^btrfs$/i) { $format = 'Btrfs'; }
    elsif (defined $type_desc && $type_desc =~ /^vfat$/i) { $format = 'FAT'; }
    elsif (defined $type_desc && $type_desc =~ /linux-lvm/i) { $format = 'Linux LVM'; }
    elsif (defined $type_desc && $type_desc =~ /linux-raid/i) { $format = 'Linux RAID'; }
    elsif (defined $type_desc && $type_desc =~ /ntfs/i) { $format = 'NTFS'; }
    elsif (defined $type_desc && $type_desc =~ /fat32/i) { $format = 'FAT32'; }
    elsif (defined $type_desc && $type_desc =~ /fat|msdos/i) { $format = 'FAT'; }
    elsif (defined $type_desc && $type_desc =~ /ms-basic/i) { $format = 'FAT/NTFS'; }
    elsif ($raw ne '' && $raw =~ /^\d+$/) {
        my $code = int($raw);
        if ($code == 7) { $format = 'NTFS'; }
        elsif ($code == 11 || $code == 12) { $format = 'FAT32'; }
        elsif ($code == 6 || $code == 14) { $format = 'FAT'; }
    }
    elsif (defined $type_desc && $type_desc =~ /linux/i) { $format = 'Linux'; }
    elsif (defined $type_desc && $type_desc =~ /apple-ufs/i) { $format = 'Apple UFS'; }
    elsif (defined $type_desc && $type_desc =~ /apple-hfs/i) { $format = 'HFS+'; }
    elsif (defined $type_desc && $type_desc =~ /apple-raid/i) { $format = 'Apple RAID'; }
    elsif (defined $type_desc && $type_desc =~ /freebsd-ufs/i) { $format = 'FreeBSD UFS'; }
    elsif (defined $type_desc && $type_desc =~ /freebsd-zfs/i) { $format = 'FreeBSD ZFS'; }
    else {
        if (defined $args{'part_label'} && $args{'part_label'} =~ /^swap\d*$/i) {
            $format = 'Swap';
            $usage = $text{'disk_swap'} || 'Swap device';
            $role = $text{'disk_swap_role'} || 'Swap memory';
        }
    }
    if ($usage =~ /Unused|No usage/i) {
        if ($format ne '-' && $format !~ /ZFS/i && $format ne 'Swap') {
            $usage = "In use ($format)";
            $role = $format if ($role eq '-');
        }
    }
    return ($format, $usage, $role);
}
1;
