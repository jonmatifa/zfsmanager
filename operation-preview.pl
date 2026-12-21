# Loaded by cmd.cgi after POST, CSRF, module and ACL checks.
use strict;
use warnings;
use Digest::SHA qw(hmac_sha256_hex);
our (%in, %config, %text);

sub operation_inventory {
    my ($root, $recursive) = @_;
    my $depth = $recursive ? '-r' : '-d 1';
    my $cmd = "zfs list -H -p $depth -t filesystem,volume,snapshot,bookmark ".
              "-o name,type,guid,createtxg,used,refer,clones,userrefs,mountpoint ".shell_quote($root);
    my $out = `$cmd 2>&1`;
    error(h($out || 'Cannot read ZFS inventory')) if $? != 0;
    my %rows;
    foreach my $line (split /\n/, $out) {
        my @fields = split /\t/, $line, -1;
        error('Incomplete ZFS inventory') unless @fields == 9 && $fields[2] =~ /^\d+$/ && $fields[3] =~ /^\d+$/;
        my %row;
        @row{qw(name type guid txg used refer clones holds mount)} = @fields;
        error('Unexpected ZFS inventory entry') if exists $rows{$row{name}} ||
            $row{name} !~ m{^\Q$root\E(?:$|[/@#])} || $row{type} !~ /^(filesystem|volume|snapshot|bookmark)$/;
        $rows{$row{name}} = \%row;
    }
    error('Dataset not found') unless $rows{$root} && $rows{$root}{type} =~ /^(filesystem|volume)$/;
    return \%rows;
}

sub operation_plan {
    my $kind = $in{cmd};
    my $pool = $kind eq 'pooldestroy';
    my $dataset = $kind eq 'zfsdestroy';
    my $rollback = $kind eq 'rollback';
    my $batch = $kind eq 'multisnap';
    my $recursive = !$pool && !$rollback && !$batch && ($in{force} // '') eq '-r';
    my $unmount = ($pool && ($in{force} // '') eq '-f') ||
                  ($dataset && ($in{force_unmount} // '') eq '-f');
    my %params = (cmd => $kind);
    $params{force} = '-r' if $recursive;
    $params{$pool ? 'force' : 'force_unmount'} = '-f' if $unmount;
    my (@targets, %seen);
    if ($batch) {
        @targets = grep { length && !$seen{$_}++ } split /[;\0]/, $in{select};
        error('Select at least one snapshot') unless @targets;
        $params{select} = join(';', @targets);
    } else {
        my $field = $pool ? 'pool' : $dataset ? 'zfs' : 'snapshot';
        $params{$field} = $in{$field};
        @targets = ($in{$field});
    }
    my (@rows, @commands, @blocked, %inventories);
    my $remove_newer = 0;
    foreach my $target (@targets) {
        error('Invalid operation target') unless defined $target && $target =~ m{\A[A-Za-z0-9][A-Za-z0-9_.:/-]*(?:\@[A-Za-z0-9_.:-]+)?\z};
        my ($root, $tag) = split /\@/, $target;
        error('Invalid target type') if ($pool || $dataset) ? defined $tag : !defined $tag;
        error('Use pool deletion for a pool root') if $dataset && $root !~ m{/};
        my $inv = $inventories{$root} ||= operation_inventory($root, $pool || $dataset || $recursive);
        my $chosen = $inv->{$target};
        error('Target no longer exists') unless $chosen && (!defined $tag || $chosen->{type} eq 'snapshot');
        if ($rollback) {
            push @rows, { %{$inv->{$root}}, action => 'Revert data' }, { %$chosen, action => 'Restore from' };
        }
        my @names = $batch || ($kind eq 'snpdestroy' && !$recursive) ? ($target) : sort keys %$inv;
        foreach my $name (@names) {
            my $r = $inv->{$name};
            my $action = 'Delete';
            if ($rollback) {
                next unless $name =~ /^\Q$root\E[\@#]/ && $r->{txg} > $chosen->{txg};
                $remove_newer = 1;
            } elsif ($pool || $dataset) {
                if ($dataset && !$recursive && $name ne $target && $r->{type} ne 'bookmark') {
                    $action = 'Dependency';
                    push @blocked, 'Select recursive deletion to include dependent datasets and snapshots.';
                }
            } else {
                next unless $name eq $target || ($recursive && $name =~ m{^\Q$root\E/.+\@\Q$tag\E$});
            }
            if (!$pool && $action eq 'Delete' && $r->{type} eq 'snapshot') {
                push @blocked, "$name has dependent clones." if $r->{clones} ne '-';
                push @blocked, "$name has active holds." if $r->{holds} ne '0' && $r->{holds} ne '-';
            }
            push @rows, { %$r, action => $action };
        }
        my $cmd = $pool ? 'zpool destroy' : $rollback ? 'zfs rollback' : 'zfs destroy';
        $cmd .= ' -f' if $unmount;
        $cmd .= ' -r' if $recursive || $remove_newer;
        push @commands, "$cmd ".shell_quote($target);
    }
    if (($dataset && $recursive || $remove_newer) &&
        ($config{snap_destroy} ne '1' || !has_acl_permission('usnap_destroy'))) {
        push @blocked, 'Snapshot deletion is disabled or not permitted.';
    }
    # Bind approval to identities and dependencies, excluding live space counters.
    my @identity = map { join("\t", @{$_}{qw(action name type guid txg clones holds mount)}) } @rows;
    my $token = hmac_sha256_hex(join("\0", csrf_token(), $kind, @commands, @identity), get_csrf_secret());
    return { params => \%params, rows => \@rows, commands => \@commands, blocked => \@blocked,
             token => $token, newer => $remove_newer, targets => \@targets };
}

sub preview_or_execute {
    my $plan = operation_plan();
    my $rollback = $in{cmd} eq 'rollback';
    my $first = $plan->{targets}[0];
    my ($root) = split /\@/, $first;
    my @back = $in{cmd} eq 'multisnap' ? ('index.cgi?mode=snapshot', 'Snapshots')
             : ('status.cgi?'.($rollback || $in{cmd} eq 'snpdestroy' ? 'snap' :
                               $in{cmd} eq 'pooldestroy' ? 'pool' : 'zfs').'='.u($first), h($first));
    my $approved = ($in{preview_token} // '') eq $plan->{token};
    if ($approved && !@{$plan->{blocked}} && ($in{confirm} // '') eq 'yes' &&
        (!$plan->{newer} || ($in{remove_newer} // '') eq 'yes')) {
        for my $i (0 .. $#{$plan->{commands}}) {
            my $cmd = $plan->{commands}[$i];
            if ($in{cmd} eq 'multisnap') {
                my $result = `$cmd 2>&1`;
                my $ok = $? == 0;
                print h($cmd), '<br>', ($ok ? $text{cmd_success} : $text{cmd_error}.' '.h($result)), '<br>';
            } else {
                return @back unless ui_cmd($first, $cmd, 60);
            }
        }
        return ('status.cgi?zfs='.u($root), h($root)) if $rollback || $in{cmd} eq 'snpdestroy';
        return ('index.cgi?mode=pools', 'Pools') if $in{cmd} eq 'pooldestroy';
        return ('index.cgi?mode=zfs', 'File systems') if $in{cmd} eq 'zfsdestroy';
        return @back;
    }

    print $rollback ? '<h3>Rollback preview</h3>' : '<h3>Deletion preview</h3>';
    if ($in{preview_token}) {
        print '<strong>', ($approved ? 'Complete all confirmations to proceed.' :
            'The affected objects or options changed. Review the updated preview.'), '</strong><br>';
    }
    if ($rollback) {
        print '<p>All changes to <b>'.h($root).'</b> since '.h($first).
              ' will be lost. Child datasets are not rolled back. Stop active writers before continuing.</p>';
    }
    print '<p>The entire pool and all its contents will be destroyed.</p>' if $in{cmd} eq 'pooldestroy';
    print '<p>Each selected snapshot is deleted separately. Some deletions may succeed even if others fail.</p>'
        if $in{cmd} eq 'multisnap';
    print ui_columns_start(['Action', 'Name', 'Type', 'Used', 'Referenced', 'Clones', 'Holds', 'Mountpoint']);
    my %counts;
    for my $r (@{$plan->{rows}}) {
        $counts{$r->{type}}++ if $r->{action} eq 'Delete';
        my @sizes = map { /^\d+$/ ? to_iec($_) : '-' } @$r{qw(used refer)};
        print ui_columns_row([map { h($_) } (@$r{qw(action name type)}, @sizes, @$r{qw(clones holds mount)})]);
    }
    print ui_columns_end();
    print '<p>To delete &mdash; '.join(', ', map { h($_).' ('.$counts{$_}.')' } sort keys %counts).'</p>' if %counts;
    print '<p>Space usage includes shared blocks and does not predict freed space.</p>';
    print '<pre>'.h(join("\n", @{$plan->{commands}})).'</pre>';
    if ($in{cmd} eq 'snpdestroy' && !$plan->{params}{force}) {
        print ui_post_action_link('Preview deletion of matching snapshots on child datasets', 'cmd.cgi',
            { %{$plan->{params}}, force => '-r' }), '<br>';
    }
    my %shown;
    for my $reason (@{$plan->{blocked}}) {
        print '<strong>'.h($reason).'</strong><br>' unless $shown{$reason}++;
    }
    unless (@{$plan->{blocked}}) {
        print ui_form_start('cmd.cgi', 'post'), ui_csrf_hidden();
        print ui_hidden($_, $plan->{params}{$_}) for sort keys %{$plan->{params}};
        print ui_hidden('preview_token', $plan->{token});
        print ui_checkbox('remove_newer', 'yes', 'Delete the newer snapshots and bookmarks listed above.'), '<br>'
            if $plan->{newer};
        print ui_checkbox('confirm', 'yes', 'I understand that the changes above are irreversible.'), '<br>';
        print ui_submit($rollback ? 'Roll back dataset' : 'Delete listed objects'), ui_form_end();
    }
    return @back;
}
1;
