# Sourced by launch.sh / fetch.sh / status.sh: ssh / rsync / scp to a build host (host NN -> TAU_HOST_FMT) with the account's askpass
# helper; account, hosts, run root and local mirror come from site.cfg.  Never handles passwords; an authentication failure ends the caller.
. "$(dirname "${BASH_SOURCE[0]}")/site.cfg"
export SSH_ASKPASS=$SSH_ASKPASS_HELPER SSH_ASKPASS_REQUIRE=force DISPLAY=x
thost() { printf "$TAU_HOST_FMT" "$1"; }
tssh() { local h=$1; shift; timeout "${TAU_TIMEOUT:-60}" ssh -n -o ConnectTimeout=10 -l "$TAU_USER" "$(thost "$h")" "$@"; }
tget() { local h=$1 src=$2 dst=$3; shift 3; timeout "${TAU_TIMEOUT:-600}" rsync -a "$@" -e "ssh -o ConnectTimeout=10 -l $TAU_USER" "$(thost "$h"):$src" "$dst"; }
tput() { local h=$1 dst=$2; shift 2; timeout "${TAU_TIMEOUT:-600}" scp -o ConnectTimeout=10 "$@" "$TAU_USER@$(thost "$h"):$dst"; }
