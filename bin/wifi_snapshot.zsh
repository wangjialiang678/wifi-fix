# Read historical typeset -p snapshots and plain assignments as data. The
# caller declares the restore fields locally so verify_effective_proxy can
# read them through zsh's dynamic scope. Publish only after full validation.
load_wifi_snapshot() {
  emulate -L zsh
  [[ $# == 1 ]] || return 1
  local decoded dns_list
  decoded="$(/usr/bin/perl - "$1" <<'PERL'
use strict;
use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK);
use Socket qw(AF_INET AF_INET6 inet_pton);

# Check the open file itself. Never follow a substituted link or block on a FIFO.
sysopen(my $fh, $ARGV[0], O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit 1;
my @st = stat($fh);
@st && -f _ && $st[4] == $> && !($st[2] & 0022) && $st[7] <= 65536 or exit 1;
my $n = sysread($fh, my $data, 65537);
defined($n) && $n == $st[7] && $data !~ /[\x00-\x09\x0b-\x1f\x7f]/ or exit 1;

my @fields = qw(WIFI_SERVICE snapshot_device snapshot_preserves_proxy dns_auto dns_servers
                web_enabled web_server web_port secure_enabled secure_server secure_port
                socks_enabled socks_server socks_port pac_enabled pac_url discovery_enabled);
my %known = map { $_ => 1 } @fields;
my %state;

sub literal {
    my ($s) = @_;
    return $s if $s =~ m{\A[A-Za-z0-9_./:@%+,=~-]*\z};
    $s =~ /\A'(.*)'\z/ or exit 1;
    $s = $1;
    # typeset quotes embedded apostrophes as '\''. NUL was excluded above.
    $s =~ s/'\\''/\x00/g;
    $s !~ /['\x60]|\$[({]/ or exit 1;
    $s =~ tr/\x00/'/;
    return $s;
}

chomp $data;
for my $line (split /\n/, $data, -1) {
    $line =~ /\A(?:typeset (?:-(g|a|ga|ag) )?)?([A-Za-z_]+)=(.*)\z/ or exit 1;
    my ($flags, $name, $value) = ($1 // "", $2, $3);
    $known{$name} && !exists($state{$name}) or exit 1;
    if ($name eq "dns_servers") {
        $value =~ /\A\((.*?)\)\z/ or exit 1;
        my @servers = map { literal($_) } split " ", $1;
        for my $address (@servers) {
            my ($ip, $zone) = $address =~ /\A([a-fA-F0-9:.]+)(?:%([A-Za-z0-9_.-]+))?\z/ or exit 1;
            defined(inet_pton(AF_INET6, $ip)) ||
                (!defined($zone) && defined(inet_pton(AF_INET, $ip))) or exit 1;
        }
        $state{$name} = join " ", @servers;
    } else {
        $flags !~ /a/ or exit 1;
        $state{$name} = literal($value);
    }
}

# Early backups predate both device binding and the preserve-proxy marker.
if (!exists($state{snapshot_device}) && !exists($state{snapshot_preserves_proxy})) {
    $state{snapshot_device} = "";
    $state{snapshot_preserves_proxy} = "0";
} else {
    ($state{snapshot_device} // "") =~ /\A[A-Za-z0-9_]+\z/ or exit 1;
}
keys(%state) == @fields or exit 1;
$state{WIFI_SERVICE} =~ /\A[^-]/ or exit 1;
$state{snapshot_preserves_proxy} =~ /\A[01]\z/ or exit 1;
$state{dns_auto} eq ($state{dns_servers} eq "" ? "1" : "0") or exit 1;
for my $kind (qw(web secure socks)) {
    my ($enabled, $server, $port) = @state{map { $kind . "_" . $_ } qw(enabled server port)};
    $enabled =~ /\A(?:Yes|No)\z/ or exit 1;
    $server =~ /\A(?:\(null\)|[A-Za-z0-9_.:%\[\]-]*)\z/ && $server !~ /^-/ or exit 1;
    $port eq "" || ($port =~ /\A[0-9]{1,5}\z/ && $port <= 65535) or exit 1;
    $enabled eq "No" || ($server ne "" && $server ne "(null)" && $port > 0) or exit 1;
}
$state{pac_enabled} =~ /\A(?:Yes|No)\z/ && $state{discovery_enabled} =~ /\A(?:On|Off)\z/ or exit 1;
my $pac = $state{pac_url};
$pac =~ m{\A(?:https?|file)://\S+\z}i ||
    ($state{pac_enabled} eq "No" && ($pac eq "" || $pac eq "(null)")) or exit 1;

# A non-whitespace separator preserves empty endpoints and spaces in service names.
print join "\x1f", @state{@fields};
PERL
)" || return 1
  IFS=$'\x1f' read -r WIFI_SERVICE snapshot_device snapshot_preserves_proxy dns_auto dns_list \
    web_enabled web_server web_port secure_enabled secure_server secure_port \
    socks_enabled socks_server socks_port pac_enabled pac_url discovery_enabled <<< "$decoded" || return 1
  dns_servers=()
  if [[ -n "$dns_list" ]]; then
    dns_servers=("${(@s: :)dns_list}")
  fi
  return 0
}
