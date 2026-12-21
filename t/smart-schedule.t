use strict;
use warnings;
use Test::More;
use Time::Local qw(timelocal);

sub h { return $_[0] }
require './smart-monitor.pl';

my $rows = { 'tank/a' => {disk => '/dev/ada1', level => 'OK', health => 'PASSED', temp => '38 C'} };
my $start = timelocal(0, 20, 19, 21, 11, 2026);
my $hourly = '20 * * * * /module/smart-monitor.pl';

sub status_at {
    my ($tab, $updated, $now) = @_;
    return ui_smart_summary($rows, $updated, $now, $tab);
}

like(status_at($hourly, $start + 1, $start + 3599), qr/monitoring active.*20:20/,
     '19:20:01 reading stays fresh at 20:19:59');
like(status_at($hourly, $start + 1, $start + 3899), qr/monitoring active.*21:20/,
     'next check advances while grace period is still active');
like(status_at($hourly, $start + 1, $start + 3900), qr/readings stale/,
     'missing hourly reading triggers warning at 20:25');
like(status_at($hourly, $start, $start + 7201), qr/readings stale/,
     'another missed run does not reset grace');
like(status_at($hourly, $start + 3901, $start + 4000), qr/monitoring active/,
     'late reading clears warning');
like(status_at('20,25 * * * * /module/smart-monitor.pl', $start, $start + 600),
     qr/readings stale/, 'uneven schedule uses first missed run');
like(status_at('20 19 * * * /module/smart-monitor.pl', $start, $start + 86400),
     qr/monitoring active/, 'daily run gets time to finish');
like(status_at('', $start, $start + 901), qr/readings stale.*Unverified/,
     'unverified schedule retains fifteen-minute fallback');
like(status_at($hourly, $start + 61, $start), qr/readings stale/,
     'future timestamp still triggers clock warning');
done_testing();
