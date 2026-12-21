#!/usr/bin/env perl
use strict;
use warnings;
use FindBin ();
use File::Temp ();
use Fcntl qw(:flock);
use JSON::PP ();
our ($module_var_directory);

# Cron must resolve the module before it can load any versioned Webmin code.
sub smart_cron_command {
    my ($dir, $perl, $module, $miniserv) = @_;
    $module ||= 'zfsmanager';
    die "Invalid Webmin module name" unless $module =~ /\A[\w.-]+\z/ && $module !~ /^\./;
    my $env = 'WEBMIN_CONFIG='.shell_quote($dir);
    $env .= ' MINISERV_CONFIG='.shell_quote($miniserv) if $miniserv;
    my $code = q{open F,"<",$ENV{MINISERV_CONFIG} || "$ENV{WEBMIN_CONFIG}/miniserv.conf" or die $!; }
             . q{while (<F>) { $r[defined $1 ? $1+1 : 0]=$2 if m{^(?:root|extraroot_(\d+))=(/[^\r\n]*)} } }
             . q{for (grep defined,@r) { $s="$_/$ARGV[0]/smart-monitor.pl"; next unless -f $s; exec $^X,$s or die $! } }
             . q{die "Cannot locate SMART monitor in Webmin roots\n"};
    return join(' ', $env, shell_quote($perl), '-e', shell_quote($code), shell_quote($module));
}

sub smart_changes {
    my ($previous, $current) = @_;
    my @messages;
    for my $id (sort keys %$current) {
        my $row = $current->{$id};
        my $old = exists $previous->{$id} ? $previous->{$id}{level} : 'OK';
        next if $old eq $row->{level};
        my $label = $row->{level} eq 'OK' ? 'RECOVERED' : $row->{level};
        push @messages, "$label $id ($row->{disk}) temperature $row->{temp}, SMART $row->{health}";
    }
    return @messages;
}

sub collect_smart_readings {
    my $out = pool_status_output();
    my (%readings, %cache);
    for my $chunk (split /(?=^ *pool:)/m, $out) {
        next unless $chunk =~ /^ *pool:\s+(\S+)/m;
        my $pool = $1;
        my %status = zpool_status($pool, $chunk);
        for my $key (keys %status) {
            next unless $key;
            my $dev = $status{$key}{name};
            next if is_vdev_group($dev) || $dev =~ m{^/(?!dev/)};
            my (undef, $disk) = disk_paths($dev);
            my $data = defined $disk && -e $disk ? disk_smart_output($disk, \%cache) : '';
            my $health = smart_health($data);
            my $temp = smart_temperature($data);
            my $level = smart_level($temp, $health);
            $level = 'UNKNOWN' if $level eq 'OK' && $health eq 'Unknown';
            $readings{"$pool/$dev"} = {disk => $disk // '-', temp => $temp, health => $health, level => $level};
        }
    }
    die "Cannot parse pool inventory\n" if !%readings && $out !~ /no pools available/i;
    return \%readings;
}

sub read_smart_state {
    my ($dir) = @_;
    return {} unless -f "$dir/smart-state.json";
    open my $fh, '<', "$dir/smart-state.json" or die "Cannot read SMART state: $!";
    local $/;
    return JSON::PP::decode_json(<$fh>);
}

sub run_smart_monitor {
    my ($dir) = @_;
    die "Missing Webmin module state directory\n" unless $dir && -d $dir;
    open my $lock, '>>', "$dir/smart-state.lock" or die "Cannot lock SMART state: $!";
    flock($lock, LOCK_EX | LOCK_NB) or die "Another SMART check is running\n";
    my $previous = read_smart_state($dir);
    my $current = collect_smart_readings();
    my @messages = smart_changes($previous, $current);
    my $tmp = File::Temp->new(DIR => $dir, TEMPLATE => '.smart-XXXXXXXX');
    print {$tmp} JSON::PP::encode_json($current) or die "Cannot save SMART state: $!";
    close $tmp or die "Cannot close SMART state: $!";
    rename($tmp->filename, "$dir/smart-state.json") or die "Cannot update SMART state: $!";
    for my $message (@messages) {
        print "ZFS Manager: $message\n";  # cron sends output to MAILTO
        system('logger', '-t', 'zfsmanager', $message);
    }
}

unless (caller) {
    die "Run from cron or the command line only\n" if exists $ENV{REQUEST_METHOD};
    chdir $FindBin::Bin or die "Cannot locate ZFS Manager: $!";
    $ENV{WEBMIN_CONFIG} ||= -d '/usr/local/etc/webmin' ? '/usr/local/etc/webmin' : '/etc/webmin';
    $ENV{PATH} = '/sbin:/usr/sbin:/bin:/usr/bin:/usr/local/sbin:/usr/local/bin';
    $ENV{LC_ALL} = 'C';
    require './zfsmanager-lib.pl';
    run_smart_monitor($module_var_directory);
}
1;
