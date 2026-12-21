use strict;
use warnings;
use File::Temp ();
use IO::Compress::Gzip ();
use IO::Uncompress::Gunzip ();
use Digest::SHA ();
use IO::Handle ();
use Cwd ();

sub open_snapshot_stream {
    my ($snap) = @_;
    open my $stream, '-|', 'zfs', 'send', $snap or die "Cannot start zfs send: $!";
    return $stream;
}

sub backup_snapshot {
    my ($snap, $dir, $file) = @_;
    die "Invalid snapshot name" unless $snap =~ m{\A[A-Za-z][A-Za-z0-9._:/-]*\@[A-Za-z0-9._:-]+\z};
    die "Invalid backup filename" unless defined $file && $file =~ /\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/;
    $dir = Cwd::abs_path($dir);
    die "Backup directory does not exist" unless defined $dir && -d $dir;
    my $target = "$dir/$file";
    die "Backup already exists: $target" if -e $target || -l $target;

    # Same filesystem, private permissions and automatic cleanup on exceptions.
    my $tmp = File::Temp->new(DIR => $dir, TEMPLATE => '.zfs-send-XXXXXXXX', UNLINK => 1);
    binmode $tmp;
    my $gzip = IO::Compress::Gzip->new($tmp, AutoClose => 0)
        or die "Cannot start gzip: $IO::Compress::Gzip::GzipError";
    my $stream = open_snapshot_stream($snap);
    binmode $stream;
    my $digest = Digest::SHA->new(256);
    my ($buf, $bytes) = ('', 0);
    while (1) {
        my $n = read($stream, $buf, 1024 * 1024);
        die "Snapshot read failed: $!" unless defined $n;
        last unless $n;
        $digest->add($buf);
        $bytes += $n;
        $gzip->write($buf) == $n or die "Compression failed: $IO::Compress::Gzip::GzipError";
    }
    close $stream or die "zfs send failed (status $?)";
    die "Empty snapshot stream" unless $bytes;
    $gzip->close or die "Cannot finish gzip: $IO::Compress::Gzip::GzipError";
    $tmp->flush && $tmp->sync or die "Cannot flush backup: $!";
    seek($tmp, 0, 0) or die "Cannot rewind backup: $!";
    my $test = IO::Uncompress::Gunzip->new($tmp, Strict => 1, Transparent => 0, AutoClose => 0)
        or die "Cannot verify backup: $IO::Uncompress::Gunzip::GunzipError";
    my $actual = Digest::SHA->new(256);
    while (1) {
        my $n = $test->read($buf, 1024 * 1024);
        die "Backup verification failed" unless defined $n && $n >= 0;
        last unless $n;
        $actual->add($buf);
    }
    $test->close or die "Cannot finish backup verification";
    my $hash = $digest->hexdigest;
    die "Backup contents differ from the input stream" unless $actual->hexdigest eq $hash;
    my $size = -s $tmp;
    close $tmp or die "Cannot close backup: $!";
    # link fails if another writer created the destination during verification.
    link($tmp->filename, $target) or die "Cannot publish backup without overwriting: $!";
    return ($target, $size, $hash);
}
1;
