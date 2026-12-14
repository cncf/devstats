#!/usr/bin/env bash
#---------------------------------------------------------------------------------------------------------------------
# mega_health_check.sh - the HUGE all-in-one READ-ONLY DevStats infrastructure health probe.
#
# Probes everything we ever probed by hand: k8s API/nodes/pods/events, CronJobs (execution AND log analysis of the
# last job of every CronJob - catches "Completed but with errors inside"), per-project sync freshness vs each
# CronJob's own schedule, sevents_h dashboard coverage, dice (sync_probabilty) skips, affiliations (shared import +
# per-project monthly), flags/locks/1600-column-slots (via devel/devstats-flags-report.sh), Patroni/PostgreSQL
# replication/WAL/connections/vacuum blockers (transaction ID age, long transactions, forgotten sessions and their
# temporary tables), PV/PVC placement + storage, git clones presence per project PVC, per-node system
# stats over ssh (disk/inodes/mem/PSI pressures/OOM/failed units/NTP/clock skew/network bandwidth/btrfs device
# errors + recompress cron freshness/load), all ingress hosts HTTPS liveness (grafanas/statics/API/backups page),
# DevStats API Health endpoint, backups presence+freshness (nginx backups page), TLS cert expiries + stuck ACME
# challenges, DNS resolution invariants, ingress traffic assessment (overall/bots/non-bots rates from
# ingress-nginx access logs; info/note oriented, warns only on genuinely disturbing levels).
#
# READ ONLY: this script never creates/patches/deletes anything, anywhere. kubectl is only used with
# get/logs/exec(read-only commands: psql SELECT, patronictl list, cat); ssh only runs read-only commands.
#
# Usage (from the devstats repo root, e.g. on the FreeBSD host):
#   ./devel/mega_health_check.sh                 # report only detected issues + summary
#   VERBOSE=1 ./devel/mega_health_check.sh       # also report everything probed (OK lines) and list every ghapi2db
#                                                # repository rename (dblogs section; only their counts otherwise)
#   DEBUG=1 ./devel/mega_health_check.sh         # VERBOSE + keep raw outputs in artifacts dir + xtrace log
#
# Scope/filtering:
#   STAGES="prod test"        stages to check (default both)
#   ONLY="patroni,web"        run only listed sections
#   SKIP="cjlogs,clones"      skip listed sections
# Sections:
#   tools preflight provisioning nodes pods cronjobs cjlogs sync periods affs flags dblogs eventids durations patroni storage clones nodesys web backups certs dns traffic
#
# Tunables (env):
#   PAR=16                    parallelism for curl/dns checks       LOGS_PAR=8       parallelism for log scans
#   LOGS_TAIL=2500            log lines fetched per last-job pod    LOGS_MODE=all    all|failed|off
#   SSH_USER=root             NODES="n1 n2"  override node list     SSH_OPTS=...     extra ssh options
#   FRESH_6H_WARN=8 FRESH_6H_CRIT=16     freshness thresholds (hours) for */6 schedules
#   FRESH_DAILY_WARN=27 FRESH_DAILY_CRIT=51   for daily schedules (giants roll 1% dice too)
#   FRESH_MONTHLY_WARN=840    (35d, hours) for monthly schedules (affiliations, backups)
#   SEVENTS_WARN=30           max age (hours) of sevents_h coverage in allprj/gha
#   BACKUP_WARN_DAYS=33       max age of newest backup dump per DB (backups CJ runs on the 10th/20th and backups.sh
#                             re-dumps only when age > 4d+rand(7d), so a randomly skipped DB legitimately reaches ~31d)
#   CERT_WARN_DAYS=21 CERT_CRIT_DAYS=7  TLS expiry thresholds
#   DF_WARN=80 DF_CRIT=90     disk usage % thresholds               INODE_WARN=80
#   MEM_WARN=90               node mem usage %                      PODS_MAX=200 PODS_MIN=1  pods per node
#   PSI_CPU_WARN=40 PSI_MEM_WARN=5 PSI_IO_WARN=40   avg60 "some" PSI thresholds
#   LAG_WARN_MB=512           replication/patroni lag               WAL_WARN_GB=auto pg_wal size in GB; auto = what
#                             the server may keep by its own configuration: wal_keep_size + max_wal_size
#   CONN_WARN_PCT=80          connections vs max_connections        SKEW_WARN=5      clock skew seconds
#   XID_AGE_MARGIN_M=20 XID_AGE_CRIT_M=1000   transaction ID age (millions) of the oldest database: WARN when above
#                             autovacuum_freeze_max_age + margin (autovacuum is not freezing it), CRIT when above crit
#   XACT_WARN_HOURS=24        WARN when a transaction is open longer than this (vacuum cannot clean up behind it)
#   OLD_SESSION_DAYS=1 TEMP_WARN_DAYS=7   NOTE for sessions older than the first value that were started inside the
#                             database pod (local socket; a forgotten 'kubectl exec ... psql', not postgres_fdw) or
#                             own temporary tables (autovacuum cannot freeze them): WARN if older than the second
#   PG_SUPERUSER=postgres     role of the PostgreSQL passes of section patroni inside the primary pod (read-only
#                             sessions): it can read replication details, the WAL directory and the sessions of
#                             every role; PG_USER cannot - it is only the fallback when PG_SUPERUSER cannot connect
#   RESTARTS_WARN=50          container restarts                    HTTP_TIMEOUT=15  per-request curl timeout
#   RECOMPRESS_MAX_DAYS=35    max age of last btrfs-recompress run
#   DBLOGS_HOURS=all          gha_logs scan window for dblogs+durations sections: 'all' (default) = every retained
#                             log row (gha_logs has its own DB-side retention), or a number of hours to narrow
#   DUR_FLEET_MULT=5          durations: NOTE when a project's avg runtime for a prog exceeds this multiple of the
#                             fleet median avg for the same prog (and is >= 10 minutes)
#   IMPORT_AFFS_WARN=27       max age (hours) of last shared affiliations import log activity
#   EVENT_ID_BAND_EPOCH=...   eventids: first epoch of the native event id bands (UTC), MUST equal the newest
#                             NativeIDBandRules row of devstatscode (eventid.go / rust eventid.rs); default 2026-09-20
#   EVENT_ID_DAYS=7           eventids: how many days of gha_events (created_at) each project DB is probed for
#   TRAFFIC_WINDOW_MIN=60     ingress traffic: access-log window (minutes) taken from ingress-nginx controller pods
#   TRAFFIC_CLASSES=...       which traffic classes to report: any of "overall bots nonbots" (default all three)
#   TRAFFIC_BOT_RE=...        case-insensitive ERE deciding bot/automation User-Agents (empty UA counts as bot)
#   TRAFFIC_RPS_NOTE=20 TRAFFIC_RPS_WARN=150   avg overall requests/s: NOTE when above, WARN only when really
#                             disturbing to the cluster (sustained WARN level over the whole window)
#   TRAFFIC_BOT_RPS_WARN=75   avg bot-only requests/s that alone counts as disturbing -> WARN
#   TRAFFIC_BOT_PCT_NOTE=85   NOTE when bots exceed this % of all requests
#   TRAFFIC_5XX_NOTE=1 TRAFFIC_5XX_WARN=5      % of 5xx responses (min 200 requests): NOTE/WARN (cluster distress)
#   TRAFFIC_P95_NOTE=5        NOTE when p95 request latency (s) exceeds this
#   TRAFFIC_TOPIP_PCT_NOTE=40 NOTE when a single client IP produces more than this % of requests (only when real
#                             client IPs are visible - with a cloud LB all traffic may appear as one internal IP)
#   TRAFFIC_CTL_ERR_NOTE=1000 NOTE when ingress controller emits more than this many warning/error log lines in window
#   KNOWN_DOWN_HOSTS_RE=...   optional: hosts matching this regex report as NOTE instead of WARN/CRIT in web/certs/dns (default: unset - all failures are real issues)
#                             (default: graphql.org family awaiting DNS flip to Linode)
#   ARCHIVED_DBS_RE=...       DB/project names matching this regex are skipped (archived/merged projects)
#   PROVISIONING_RE=...       optional: DB/project names matching this regex are treated as "being provisioned/merged"
#                             (NOTE instead of WARN/CRIT for the expected side effects) even without a detectable
#                             provision/bootstrap pod; by default that state is auto-detected from pods (see provisioning section)
#
# Exit codes: 0 = all OK, 1 = notices only, 2 = warnings, 3 = criticals.
#---------------------------------------------------------------------------------------------------------------------
set -u
set -o pipefail
export LC_ALL=C

VERBOSE="${VERBOSE:-0}"
DEBUG="${DEBUG:-0}"
[ "$DEBUG" = "1" ] && VERBOSE=1
STAGES="${STAGES:-prod test}"
ONLY="${ONLY:-}"
SKIP="${SKIP:-}"
PAR="${PAR:-16}"
LOGS_PAR="${LOGS_PAR:-8}"
LOGS_TAIL="${LOGS_TAIL:-2500}"
LOGS_MODE="${LOGS_MODE:-all}"
SSH_USER="${SSH_USER:-root}"
SSH_OPTS="${SSH_OPTS:--o ConnectTimeout=6 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR}"
FRESH_6H_WARN="${FRESH_6H_WARN:-8}"
FRESH_6H_CRIT="${FRESH_6H_CRIT:-16}"
FRESH_DAILY_WARN="${FRESH_DAILY_WARN:-27}"
FRESH_DAILY_CRIT="${FRESH_DAILY_CRIT:-51}"
FRESH_MONTHLY_WARN="${FRESH_MONTHLY_WARN:-840}"
SEVENTS_WARN="${SEVENTS_WARN:-30}"
BACKUP_WARN_DAYS="${BACKUP_WARN_DAYS:-33}"
CERT_WARN_DAYS="${CERT_WARN_DAYS:-21}"
CERT_CRIT_DAYS="${CERT_CRIT_DAYS:-7}"
DF_WARN="${DF_WARN:-80}"
DF_CRIT="${DF_CRIT:-90}"
INODE_WARN="${INODE_WARN:-80}"
MEM_WARN="${MEM_WARN:-90}"
PODS_MAX="${PODS_MAX:-200}"
PODS_MIN="${PODS_MIN:-1}"
PSI_CPU_WARN="${PSI_CPU_WARN:-40}"
PSI_MEM_WARN="${PSI_MEM_WARN:-5}"
PSI_IO_WARN="${PSI_IO_WARN:-40}"
LAG_WARN_MB="${LAG_WARN_MB:-512}"
WAL_WARN_GB="${WAL_WARN_GB:-auto}"
CONN_WARN_PCT="${CONN_WARN_PCT:-80}"
XID_AGE_MARGIN_M="${XID_AGE_MARGIN_M:-20}"
XID_AGE_CRIT_M="${XID_AGE_CRIT_M:-1000}"
XACT_WARN_HOURS="${XACT_WARN_HOURS:-24}"
OLD_SESSION_DAYS="${OLD_SESSION_DAYS:-1}"
TEMP_WARN_DAYS="${TEMP_WARN_DAYS:-7}"
SKEW_WARN="${SKEW_WARN:-5}"
RESTARTS_WARN="${RESTARTS_WARN:-50}"
HTTP_TIMEOUT="${HTTP_TIMEOUT:-15}"
RECOMPRESS_MAX_DAYS="${RECOMPRESS_MAX_DAYS:-35}"
PG_CONTAINER="${PG_CONTAINER:-devstats-postgres}"
PG_USER="${PG_USER:-gha_admin}"
PG_SUPERUSER="${PG_SUPERUSER:-postgres}"
DBLOGS_HOURS="${DBLOGS_HOURS:-all}"
if [ "$DBLOGS_HOURS" = "all" ] || [ "$DBLOGS_HOURS" = "0" ]; then
  DBLOGS_PRED="true"           # gha_logs has its own retention - scan everything it still holds
  DBLOGS_DESC="all retained logs"
else
  DBLOGS_PRED="dt > now() - interval '${DBLOGS_HOURS} hours'"
  DBLOGS_DESC="last ${DBLOGS_HOURS}h"
fi
# import_affs lists what an import changed: logins and company names, never errors (a login can be 'errordeveloper')
AFFS_CHANGES_PRED="(msg like 'Added actor: %' or msg like 'Updated actor: %' or msg like 'Added company: %' or msg like 'Removed company: %' or msg like 'Changed affiliations: %')"
DUR_FLEET_MULT="${DUR_FLEET_MULT:-5}"
IMPORT_AFFS_WARN="${IMPORT_AFFS_WARN:-27}"
EVENT_ID_BAND_EPOCH="${EVENT_ID_BAND_EPOCH:-2026-09-20 00:00:00}"
EVENT_ID_DAYS="${EVENT_ID_DAYS:-7}"
TRAFFIC_WINDOW_MIN="${TRAFFIC_WINDOW_MIN:-60}"
TRAFFIC_CLASSES="${TRAFFIC_CLASSES:-overall bots nonbots}"
# broad automation/crawler UA detector: classic crawlers, SEO bots, AI crawlers, http libraries, scanners
TRAFFIC_BOT_RE="${TRAFFIC_BOT_RE:-bot|crawl|spider|slurp|scrap|curl|wget|python|go-http|java/|okhttp|httpclient|libwww|headless|phantom|lighthouse|pingdom|uptime|monitor|semrush|ahrefs|mj12|petal|yandex|baidu|bingpreview|gpt|claude|openai|oai-search|perplexity|anthropic|amazonbot|bytespider|facebookexternal|meta-external|applebot|duckduck|censys|shodan|zgrab|masscan|nuclei|dataprovider}"
TRAFFIC_RPS_NOTE="${TRAFFIC_RPS_NOTE:-20}"
TRAFFIC_RPS_WARN="${TRAFFIC_RPS_WARN:-150}"
TRAFFIC_BOT_RPS_WARN="${TRAFFIC_BOT_RPS_WARN:-75}"
TRAFFIC_BOT_PCT_NOTE="${TRAFFIC_BOT_PCT_NOTE:-85}"
TRAFFIC_5XX_NOTE="${TRAFFIC_5XX_NOTE:-1}"
TRAFFIC_5XX_WARN="${TRAFFIC_5XX_WARN:-5}"
TRAFFIC_P95_NOTE="${TRAFFIC_P95_NOTE:-5}"
TRAFFIC_TOPIP_PCT_NOTE="${TRAFFIC_TOPIP_PCT_NOTE:-40}"
TRAFFIC_CTL_ERR_NOTE="${TRAFFIC_CTL_ERR_NOTE:-1000}"
# hosts expected down (graphql.org family awaits DNS flip to Linode; Cloudflare TLS fails until then)
KNOWN_DOWN_HOSTS_RE="${KNOWN_DOWN_HOSTS_RE:-}"
# archived/merged projects (source: devstats:metrics/all/sync_vars.yaml) - skipped wherever they appear
ARCHIVED_DBS_RE="${ARCHIVED_DBS_RE:-^(brigade|smi|openservicemesh|osm|krator|ingraind|fonio|curiefense|krustlet|skooner|k8dash|curve|fabedge|kubedl|superedge|nocalhost|merbridge|devstream|teller|openelb|sealer|cni-genie|cnigenie|servicemeshperformance|xline|pravega|openmetrics|rkt|opentracing|keptn|hexa|hexapolicyorchestrator|vineyard)$}"
known_down() { [ -n "$KNOWN_DOWN_HOSTS_RE" ] && grep -qE "$KNOWN_DOWN_HOSTS_RE" <<<"$1"; }
# first DNS label of an ingress host == project url/db name for project hosts
archived_host() { archived_db "${1%%.*}"; }
archived_db() { grep -qE "$ARCHIVED_DBS_RE" <<<"$1"; }
# projects being provisioned / All CNCF being merged or re-initialized (auto-detected from pods below; forced via regex)
PROVISIONING_RE="${PROVISIONING_RE:-}"

# ----------------------------------------------------------------------------------------------- output helpers ----
N_OK=0; N_NOTE=0; N_WARN=0; N_CRIT=0
ISSUES=()
ISSUES_SEV=()  # parallel to ISSUES: 1=CRIT, 2=WARN, 3=NOTE - recap prints severity groups in that order
CUR_SECTION=""
c_red=""; c_yel=""; c_blu=""; c_grn=""; c_off=""
if [ -t 1 ]; then
  c_red=$(printf '\033[1;31m'); c_yel=$(printf '\033[1;33m'); c_blu=$(printf '\033[1;36m')
  c_grn=$(printf '\033[1;32m'); c_off=$(printf '\033[0m')
fi
section() { CUR_SECTION="$1"; echo; echo "${c_blu}===== [$1] $2 =====${c_off}"; }
ok()   { N_OK=$((N_OK+1));   [ "$VERBOSE" = "1" ] && echo "${c_grn}OK${c_off}    [$CUR_SECTION] $*"; return 0; }
note() { N_NOTE=$((N_NOTE+1)); echo "${c_blu}NOTE${c_off}  [$CUR_SECTION] $*"; ISSUES+=("${c_blu}NOTE${c_off}  [$CUR_SECTION] $*"); ISSUES_SEV+=(3); }
warn() { N_WARN=$((N_WARN+1)); echo "${c_yel}WARN${c_off}  [$CUR_SECTION] $*"; ISSUES+=("${c_yel}WARN${c_off}  [$CUR_SECTION] $*"); ISSUES_SEV+=(2); }
crit() { N_CRIT=$((N_CRIT+1)); echo "${c_red}CRIT${c_off}  [$CUR_SECTION] $*"; ISSUES+=("${c_red}CRIT${c_off}  [$CUR_SECTION] $*"); ISSUES_SEV+=(1); }
dbg()  { [ "$DEBUG" = "1" ] && echo "DEBUG [$CUR_SECTION] $*" >&2; return 0; }

run_section() {  # run_section <name> -> 0 if section enabled
  local s="$1"
  if [ -n "$ONLY" ]; then
    case ",$ONLY," in *",$s,"*) ;; *) return 1;; esac
  fi
  case ",$SKIP," in *",$s,"*) return 1;; esac
  return 0
}

TMPD="$(mktemp -d /tmp/mega_health.XXXXXX)" || { echo "cannot create tmpdir" >&2; exit 4; }
cleanup() {
  if [ "$DEBUG" = "1" ]; then
    echo; echo "DEBUG: raw artifacts kept in $TMPD"
  else
    rm -rf "$TMPD"
  fi
}
trap cleanup EXIT
[ "$DEBUG" = "1" ] && { exec 9>"$TMPD/xtrace.log"; export BASH_XTRACEFD=9; set -x; }

NOW_EPOCH="$(date +%s)"

# iso2epoch: portable ISO8601 (2026-08-27T07:00:00Z) -> epoch; GNU date then BSD date fallback.
# Also accepts openssl x509 -enddate format (Nov 26 08:38:25 2026 GMT) - used by the certs section.
iso2epoch() {
  local t="$1"
  [ -z "$t" ] && { echo 0; return; }
  date -d "$t" +%s 2>/dev/null && return
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$t" +%s 2>/dev/null && return
  date -u -j -f "%b %e %H:%M:%S %Y %Z" "$t" +%s 2>/dev/null && return
  echo 0
}
# nginx autoindex date (25-Aug-2026 13:00) -> epoch
ngx2epoch() {
  local t="$1"
  date -d "$t" +%s 2>/dev/null && return
  date -u -j -f "%d-%b-%Y %H:%M" "$t" +%s 2>/dev/null && return
  echo 0
}
age_h() { echo $(( (NOW_EPOCH - ${1:-0}) / 3600 )); }
hfmt() { local h=${1:-0}; if [ "$h" -ge 48 ]; then echo "$((h/24))d$((h%24))h"; else echo "${h}h"; fi; }
sfmt() {  # seconds -> human duration (12s / 34m56s / 5h21m)
  local s=${1:-0}
  if [ "$s" -ge 3600 ]; then echo "$((s/3600))h$(( (s%3600)/60 ))m"
  elif [ "$s" -ge 60 ]; then echo "$((s/60))m$((s%60))s"
  else echo "${s}s"; fi
}
dfmt() { local s=${1:-0}; if [ "$s" -ge 172800 ]; then hfmt $((s/3600)); else sfmt "$s"; fi; }  # seconds -> 95d20h from 2 days on

# ctx <stage> -> kubectl context args (falls back to current context if named context is absent)
ctx() {
  local st="$1"
  if kubectl config get-contexts -o name 2>/dev/null | grep -qx "$st"; then
    echo "--context $st"
  else
    echo ""
  fi
}
kc() { local st="$1"; shift; kubectl $(ctx "$st") -n "devstats-$st" "$@"; }
kca() { local st="$1"; shift; kubectl $(ctx "$st") "$@"; }

# WAN-flakiness hardening: the API path from the workstation can drop http2 connections /
# lose packets while the cluster itself is healthy - never let one failed call fake a result.
retry3() {  # retry3 <cmd...> -> 0 if any of 3 attempts succeeds
  local try
  for try in 1 2 3; do "$@" >/dev/null 2>&1 && return 0; sleep 3; done
  return 1
}
kjson() {  # kjson <outfile> <kubectl-args...> -> retried '-o json' list fetch validated with jq
  local out="$1" try; shift
  for try in 1 2 3; do
    if kubectl "$@" -o json > "$out" 2>/dev/null && jq -e '.items' "$out" >/dev/null 2>&1; then
      return 0
    fi
    dbg "kjson retry $try failed: kubectl $*"
    sleep 3
  done
  echo '{"items":[]}' > "$out"
  return 1
}

primary_pod() {  # patroni primary pod in stage
  kc "$1" get pods -l role=primary,type=postgres -o jsonpath='{.items[0].metadata.name}' 2>/dev/null
}

# in-pod psql script runner: pipe a bash script via stdin (avoids all quoting/$$-PID pitfalls)
pg_script() {  # pg_script <stage> <pod> < script-on-stdin
  kc "$1" exec -i -c "$PG_CONTAINER" "$2" -- bash -s 2>/dev/null
}

resolve_a() {  # resolve_a <name> -> ALL A records, sorted, comma-joined (host/dig/drill fallbacks)
  local n="$1" out=""
  out="$(host -t A "$n" 2>/dev/null | awk '/has address/{print $NF}' | sort | paste -sd, -)"
  [ -n "$out" ] && { echo "$out"; return; }
  out="$(dig +short A "$n" 2>/dev/null | awk '/^[0-9]/' | sort | paste -sd, -)"
  [ -n "$out" ] && { echo "$out"; return; }
  drill "$n" A 2>/dev/null | awk '$3 == "IN" && $4 == "A" {print $NF}' | sort | paste -sd, -
}

# ------------------------------------------------------------------------------------------------------- tools -----
if run_section tools; then
  section tools "required local tools"
  missing=0
  for t in kubectl jq curl ssh awk openssl; do
    if command -v "$t" >/dev/null 2>&1; then ok "$t present"; else crit "missing required tool: $t"; missing=1; fi
  done
  for t in host dig drill; do command -v "$t" >/dev/null 2>&1 && { ok "resolver tool: $t"; break; }; done
  [ "$missing" = "1" ] && { echo "aborting: install missing tools first" >&2; exit 3; }
  [ -f projects.yaml ] || warn "projects.yaml not found - run from the devstats repo root (clone checks will be limited)"
fi

# --------------------------------------------------------------------------------------------------- preflight -----
declare -A PRIMARY=()
if run_section preflight; then
  section preflight "kubernetes API + contexts + primary PG pods + metrics-server"
  for st in $STAGES; do
    if retry3 kca "$st" get --raw /readyz; then ok "[$st] apiserver /readyz"; else crit "[$st] apiserver /readyz failed (3 attempts)"; fi
    if retry3 kca "$st" get --raw /livez; then ok "[$st] apiserver /livez"; else warn "[$st] apiserver /livez failed (3 attempts)"; fi
    p="$(primary_pod "$st")"
    if [ -n "$p" ]; then PRIMARY[$st]="$p"; ok "[$st] patroni primary pod: $p"; else crit "[$st] cannot resolve patroni primary pod (label role=primary,type=postgres)"; fi
  done
  if retry3 kubectl top nodes; then ok "metrics-server responds (kubectl top nodes)"; else warn "metrics-server not responding (3 attempts) - node/pod usage checks degraded"; fi
fi

# ------------------------------------------------------------------------------------------------ provisioning -----
# A project being provisioned (pod devstats-provision-<proj>, label type=provision; runs for days) or All CNCF being
# merged/re-initialized (bootstrap/debug pod, label type=boot; devstats-provision-all) is a normal recurring state
# (devstats-helm ADDING_NEW_PROJECTS.md). Its expected side effects - no 'provisioned' flag, empty/stale
# gha_last_computed, no clones/backup yet, retried gha2db HTTP errors, crons suspended during a merge - are reported
# as NOTE while the pod is healthy and escalate only when the pod itself failed (then every check keeps its normal
# severity). Detection always runs (cheap, one pod list per stage); the section only reports.
declare -A PROVISIONING=()     # stage -> "proj db ..." names currently being provisioned/merged
declare -A PROVISIONED_RECENT=()  # stage -> names whose provision pod already Succeeded (pod not deleted yet)
declare -A PROVPODS=()         # stage -> lines: pod|kind|proj|db|state|phase|reason|exit|restarts|node|started
proj2db() { case "$1" in kubernetes) echo gha;; all) echo allprj;; *) echo "$1";; esac; }
provisioning_db() {  # provisioning_db <stage> <db-or-proj> -> 0 when being provisioned/merged (or forced by PROVISIONING_RE)
  [ -n "$PROVISIONING_RE" ] && grep -qE "$PROVISIONING_RE" <<<"$2" && return 0
  case " ${PROVISIONING[$1]:-} " in *" $2 "*) return 0;; esac
  return 1
}
provisioning_active() { [ -n "${PROVISIONING[$1]:-}" ] || [ -n "$PROVISIONING_RE" ]; }
recently_provisioned_db() { case " ${PROVISIONED_RECENT[$1]:-} " in *" $2 "*) return 0;; esac; return 1; }
all_provisioning() {  # all_provisioning <stage> <names...> -> 0 when the list is non-empty and every name is provisioning
  local st="$1" n; shift
  [ $# -gt 0 ] || return 1
  for n in "$@"; do provisioning_db "$st" "$n" || return 1; done
  return 0
}
for st in $STAGES; do
  kjson "$TMPD/provpods-$st.json" $(ctx "$st") -n "devstats-$st" get pods -l 'type in (provision,boot)' || true
  : > "$TMPD/provpods-$st.txt"
  while IFS='|' read -r pod kind proj phase reason node started restarts cstate creason cexit; do
    [ -z "$pod" ] && continue
    if [ "$kind" = "boot" ]; then proj="all"; else [ -z "$proj" ] && proj="${pod#devstats-provision-}"; fi
    db="$(proj2db "$proj")"
    names="$proj "; [ "$db" != "$proj" ] && names="$proj $db "
    state=running
    case "$phase" in
      Succeeded) state=done;;
      Failed|Unknown) state=failed;;
      Pending) state=pending;;
    esac
    case "$creason" in CrashLoopBackOff|Error|ImagePullBackOff|ErrImagePull|CreateContainerConfigError|CreateContainerError|OOMKilled) state=failed;; esac
    [ -n "$cexit" ] && [ "$cexit" != "0" ] && [ "$cstate" = "terminated" ] && state=failed
    case "$state" in
      running|pending) PROVISIONING[$st]="${PROVISIONING[$st]:-}$names";;
      done) PROVISIONED_RECENT[$st]="${PROVISIONED_RECENT[$st]:-}$names";;
    esac
    echo "$pod|$kind|$proj|$db|$state|$phase|${reason:-${creason:-}}|${cexit:-}|${restarts:-0}|${node:-}|${started:-}" >> "$TMPD/provpods-$st.txt"
  done < <(jq -r '.items[] | "\(.metadata.name)|\(.metadata.labels.type // "")|\(.metadata.labels.proj // "")|\(.status.phase // "")|\(.status.reason // "")|\(.spec.nodeName // "")|\(.status.startTime // .metadata.creationTimestamp)|\((.status.containerStatuses // [])[0].restartCount // 0)|\(((.status.containerStatuses // [])[0].state // {}) | keys[0] // "")|\((.status.containerStatuses // [])[0].state.waiting.reason // (.status.containerStatuses // [])[0].state.terminated.reason // "")|\((.status.containerStatuses // [])[0].state.terminated.exitCode // "")"' "$TMPD/provpods-$st.json" 2>/dev/null)
  PROVPODS[$st]="$TMPD/provpods-$st.txt"
done
if run_section provisioning; then
  section provisioning "projects being provisioned / All CNCF merge or reinit in progress (provision + bootstrap pods)"
  for st in $STAGES; do
    [ -n "$PROVISIONING_RE" ] && note "[$st] PROVISIONING_RE='$PROVISIONING_RE' forces matching DBs into the provisioning state"
    [ -s "${PROVPODS[$st]}" ] || { ok "[$st] no provision/bootstrap pods"; continue; }
    while IFS='|' read -r pod kind proj db state phase reason cexit restarts node started; do
      [ -z "$pod" ] && continue
      age="$(sfmt $(( NOW_EPOCH - $(iso2epoch "$started") )))"
      what="provisioning of $proj"; [ "$kind" = "boot" ] && what="bootstrap/debug pod (All CNCF merge/reinit assumed)"
      case "$state" in
        running)
          kc "$st" logs "$pod" --tail=200 > "$TMPD/provlog-$st-$pod.txt" 2>/dev/null </dev/null || true
          last="$(tail -n 1 "$TMPD/provlog-$st-$pod.txt" 2>/dev/null | head -c 160)"
          bad="$(grep -E 'panic:|fatal error:|FATAL:|exit status [1-9]|Error updating git repos' "$TMPD/provlog-$st-$pod.txt" 2>/dev/null | tail -n 1 | head -c 160)"
          note "[$st] $what in progress: pod $pod Running on $node for $age (restarts $restarts)${last:+; last log: $last}"
          [ -n "$bad" ] && warn "[$st] $what: pod $pod log tail shows an error although still running: $bad"
          ;;
        pending) note "[$st] $what: pod $pod Pending${reason:+ ($reason)} for $age";;
        done) note "[$st] $what finished: pod $pod Succeeded $age after start - follow-up steps per devstats-helm/ADDING_NEW_PROJECTS.md (env cleanup, merge into All CNCF, delete the pod)";;
        *) crit "[$st] $what FAILED: pod $pod phase=$phase${reason:+ reason=$reason}${cexit:+ exit=$cexit} restarts=$restarts on $node ($age after start) - inspect its log, delete and recreate per devstats-helm/ADDING_NEW_PROJECTS.md";;
      esac
    done < "${PROVPODS[$st]}"
  done
fi

# ------------------------------------------------------------------------------------------------------- nodes -----
NODES_LIST="${NODES:-}"
if [ -z "$NODES_LIST" ]; then
  for _try in 1 2 3; do
    NODES_LIST="$(kubectl get nodes -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)"
    [ -n "$NODES_LIST" ] && break
    sleep 3
  done
fi
if run_section nodes; then
  section nodes "node readiness, conditions, versions, usage, pods-per-node"
  kjson "$TMPD/nodes.json" get nodes
  nnodes="$(jq '.items|length' "$TMPD/nodes.json" 2>/dev/null || echo 0)"
  [ "$nnodes" = "0" ] && crit "no nodes returned by kubectl get nodes (3 attempts)"
  while IFS='|' read -r name ready sched kubelet; do
    [ -z "$name" ] && continue
    if [ "$ready" = "True" ]; then ok "node $name Ready (kubelet $kubelet)"; else crit "node $name NOT Ready (Ready=$ready)"; fi
    [ "$sched" = "true" ] && warn "node $name is unschedulable (cordoned)"
  done < <(jq -r '.items[] | "\(.metadata.name)|\((.status.conditions[]|select(.type=="Ready")).status)|\(.spec.unschedulable // false)|\(.status.nodeInfo.kubeletVersion)"' "$TMPD/nodes.json")
  # pressure conditions
  while IFS='|' read -r name cond st; do
    [ "$st" = "True" ] && warn "node $name condition $cond=True"
  done < <(jq -r '.items[] | .metadata.name as $n | .status.conditions[] | select(.type=="MemoryPressure" or .type=="DiskPressure" or .type=="PIDPressure") | "\($n)|\(.type)|\(.status)"' "$TMPD/nodes.json")
  nvers="$(jq -r '.items[].status.nodeInfo.kubeletVersion' "$TMPD/nodes.json" | sort -u | wc -l | tr -d ' ')"
  [ "$nvers" -gt 1 ] && note "kubelet version skew across nodes: $(jq -r '.items[].status.nodeInfo.kubeletVersion' "$TMPD/nodes.json" | sort -u | tr '\n' ' ')" || ok "kubelet versions uniform"
  # usage
  kubectl top nodes --no-headers > "$TMPD/topnodes.txt" 2>/dev/null
  while read -r name cpu cpup mem memp; do
    [ -z "${name:-}" ] && continue
    cpv="${cpup%\%}"; mpv="${memp%\%}"
    if [ "${cpv:-0}" -ge "$MEM_WARN" ] 2>/dev/null; then warn "node $name CPU at $cpup"; else ok "node $name CPU $cpup MEM $memp"; fi
    if [ "${mpv:-0}" -ge "$MEM_WARN" ] 2>/dev/null; then warn "node $name MEM at $memp"; fi
  done < "$TMPD/topnodes.txt"
  # pods per node
  kjson "$TMPD/allpods.json" get pods -A
  while read -r cnt node; do
    [ -z "${node:-}" ] && continue
    if [ "$cnt" -gt "$PODS_MAX" ]; then warn "node $node runs $cnt pods (> $PODS_MAX)"
    elif [ "$cnt" -lt "$PODS_MIN" ]; then warn "node $node runs only $cnt pods"
    else ok "node $node runs $cnt pods"; fi
  done < <(jq -r '.items[] | select(.status.phase=="Running") | .spec.nodeName' "$TMPD/allpods.json" | sort | uniq -c | awk '{print $1" "$2}')
fi

# -------------------------------------------------------------------------------------------------------- pods -----
if run_section pods; then
  section pods "pod health, restarts, pending PVCs, completed pile-up, warning events"
  [ -f "$TMPD/allpods.json" ] || kjson "$TMPD/allpods.json" get pods -A
  # non-healthy pods
  bad=0
  while IFS='|' read -r ns name phase reason; do
    [ -z "$name" ] && continue
    bad=$((bad+1))
    warn "pod $ns/$name phase=$phase${reason:+ reason=$reason}"
  done < <(jq -r '.items[] | select(.status.phase != "Running" and .status.phase != "Succeeded") | "\(.metadata.namespace)|\(.metadata.name)|\(.status.phase)|\(.status.reason // "")"' "$TMPD/allpods.json")
  [ "$bad" = "0" ] && ok "no pods outside Running/Succeeded"
  # waiting containers (CrashLoopBackOff etc)
  while IFS='|' read -r ns name reason; do
    [ -z "$name" ] && continue
    warn "pod $ns/$name container waiting: $reason"
  done < <(jq -r '.items[] | select(.status.phase=="Running") | .metadata.namespace as $ns | .metadata.name as $n | (.status.containerStatuses // [])[] | select(.state.waiting != null) | "\($ns)|\($n)|\(.state.waiting.reason)"' "$TMPD/allpods.json")
  # restarts
  while IFS='|' read -r ns name rst; do
    [ -z "$name" ] && continue
    if [ "$rst" -ge "$RESTARTS_WARN" ]; then warn "pod $ns/$name restarts=$rst"; else note "pod $ns/$name restarts=$rst"; fi
  done < <(jq -r --argjson t 20 '.items[] | .metadata.namespace as $ns | .metadata.name as $n | (.status.containerStatuses // [])[] | select(.restartCount >= $t) | "\($ns)|\($n)|\(.restartCount)"' "$TMPD/allpods.json")
  # succeeded pile per namespace
  while read -r cnt ns; do
    [ -z "${ns:-}" ] && continue
    if [ "$cnt" -gt 300 ]; then note "$ns has $cnt Completed pods (pile-up)"; else ok "$ns Completed pods: $cnt"; fi
  done < <(jq -r '.items[] | select(.status.phase=="Succeeded") | .metadata.namespace' "$TMPD/allpods.json" | sort | uniq -c | awk '{print $1" "$2}')
  # pending PVCs
  kjson "$TMPD/pvcs.json" get pvc -A
  pend=0
  while IFS='|' read -r ns name ph; do
    [ -z "$name" ] && continue
    [ "$ph" = "Bound" ] && continue
    pend=$((pend+1)); warn "PVC $ns/$name phase=$ph"
  done < <(jq -r '.items[] | "\(.metadata.namespace)|\(.metadata.name)|\(.status.phase)"' "$TMPD/pvcs.json")
  [ "$pend" = "0" ] && ok "all PVCs Bound ($(jq '.items|length' "$TMPD/pvcs.json"))"
  # recent warning events (2h)
  kjson "$TMPD/events.json" get events -A
  ev="$(jq -r --argjson now "$NOW_EPOCH" '[.items[] | select(.type=="Warning") | (.lastTimestamp // .eventTime // .metadata.creationTimestamp) as $t | select($t != null)] | length' "$TMPD/events.json" 2>/dev/null || echo 0)"
  recent="$(jq -r '[.items[] | select(.type=="Warning")] | group_by(.reason) | map({r: .[0].reason, c: length}) | sort_by(-.c) | .[0:8][] | "\(.r)=\(.c)"' "$TMPD/events.json" 2>/dev/null | tr '\n' ' ')"
  if [ "${ev:-0}" -gt 0 ]; then note "warning events present: $ev (reasons: $recent)"; else ok "no warning events"; fi
fi

# ---------------------------------------------------------------------------------------------------- cronjobs -----
# collects per-stage: cj list json, latest job per cj, schedules; used also by sync/affs/cjlogs sections
declare -A CJJSON=() JOBSJSON=()
# json list fetch with retries - single http2 drops must not silently yield empty lists
kcj() {  # kcj <stage> <outfile> <kubectl-get-args...> -> 0 on valid json with .items
  local st="$1" out="$2"; shift 2
  kjson "$out" $(ctx "$st") -n "devstats-$st" get "$@"
}
collect_cj() {
  local st="$1"
  [ -n "${CJJSON[$st]:-}" ] && return
  kcj "$st" "$TMPD/cj-$st.json" cj || warn "[$st] listing CronJobs failed after 3 attempts (flaky API?) - dependent checks incomplete"
  kcj "$st" "$TMPD/jobs-$st.json" jobs || warn "[$st] listing Jobs failed after 3 attempts (flaky API?) - dependent checks incomplete"
  CJJSON[$st]="$TMPD/cj-$st.json"; JOBSJSON[$st]="$TMPD/jobs-$st.json"
  # latest job per owning CJ: cj|job|active|succeeded|failed|start|completion
  jq -r '.items[] | select((.metadata.ownerReferences // []) | length > 0) |
    "\(.metadata.ownerReferences[0].name)|\(.metadata.name)|\(.status.active // 0)|\(.status.succeeded // 0)|\(.status.failed // 0)|\(.status.startTime // "")|\(.status.completionTime // "")|\(.metadata.creationTimestamp)"' \
    "$TMPD/jobs-$st.json" | sort -t'|' -k1,1 -k8,8 | awk -F'|' '{last[$1]=$0} END{for (k in last) print last[k]}' > "$TMPD/lastjob-$st.txt"
  # schedule map
  jq -r '.items[] | "\(.metadata.name)|\(.spec.schedule)|\(.spec.suspend // false)|\(.status.lastScheduleTime // "")|\(.status.lastSuccessfulTime // "")|\(.metadata.creationTimestamp)"' "$TMPD/cj-$st.json" > "$TMPD/cjsched-$st.txt"
}
# schedule -> max expected interval hours (heuristic: */N hours -> N, fixed daily -> 24, DOM-based -> monthly)
sched_interval_h() {
  local sched="$1" min hr dom
  min="$(echo "$sched" | awk '{print $1}')"; hr="$(echo "$sched" | awk '{print $2}')"; dom="$(echo "$sched" | awk '{print $3}')"
  case "$hr" in
    \*/*) echo "${hr#*/}"; return;;
    \*) echo 1; return;;
  esac
  case "$dom" in
    \*) echo 24; return;;
    *) echo 744; return;;   # DOM-restricted -> monthly-ish
  esac
}
if run_section cronjobs; then
  section cronjobs "suspends, missed schedules, stuck active jobs, orphan manual jobs"
  for st in $STAGES; do
    collect_cj "$st"
    ncj="$(jq '.items|length' "${CJJSON[$st]}")"
    ok "[$st] $ncj CronJobs inventoried"
    while IFS='|' read -r name sched susp lastsched lastok created; do
      [ -z "$name" ] && continue
      if [ "$susp" = "true" ]; then
        if provisioning_active "$st"; then note "[$st] CronJob $name is SUSPENDED (provisioning/merge in progress: $(echo ${PROVISIONING[$st]:-$PROVISIONING_RE}))"; else warn "[$st] CronJob $name is SUSPENDED"; fi
      fi
      iv="$(sched_interval_h "$sched")"
      if [ -n "$lastsched" ]; then
        a=$(age_h "$(iso2epoch "$lastsched")")
        if [ "$a" -gt $((iv*2+2)) ]; then
          warn "[$st] CronJob $name missed schedules: lastScheduleTime $(hfmt $a) ago (interval ${iv}h, schedule '$sched')"
        else
          ok "[$st] CronJob $name scheduling on time (last $(hfmt $a) ago, '$sched')"
        fi
      else
        cage=$(age_h "$(iso2epoch "$created")")
        # DOM-restricted (monthly) schedules fire the first time up to 31d + time-of-day after creation
        slack=2; [ "$iv" -ge 744 ] && slack=72
        if [ "$cage" -gt $((iv+slack)) ]; then
          warn "[$st] CronJob $name NEVER scheduled although $(hfmt $cage) old (interval ${iv}h, schedule '$sched')"
        else
          ok "[$st] CronJob $name not due yet (CJ $(hfmt $cage) old, interval ${iv}h)"
        fi
      fi
    done < "$TMPD/cjsched-$st.txt"
    # stuck active jobs > 48h
    while IFS='|' read -r cj job active succ fail start compl created; do
      [ -z "$cj" ] && continue
      if [ "$active" -gt 0 ] && [ -n "$start" ]; then
        a=$(age_h "$(iso2epoch "$start")")
        [ "$a" -ge 48 ] && warn "[$st] job $job (CJ $cj) still ACTIVE after $(hfmt $a)"
      fi
    done < "$TMPD/lastjob-$st.txt"
    # orphan (non-CJ-owned) jobs older than 2 days
    while IFS='|' read -r job created; do
      [ -z "$job" ] && continue
      a=$(age_h "$(iso2epoch "$created")")
      [ "$a" -ge 48 ] && note "[$st] standalone job $job is $(hfmt $a) old (manual leftover?)"
    done < <(jq -r '.items[] | select((.metadata.ownerReferences // []) | length == 0) | "\(.metadata.name)|\(.metadata.creationTimestamp)"' "${JOBSJSON[$st]}")
  done
fi

# ------------------------------------------------------------------------------------------------------ cjlogs -----
# The deep probe: for the LAST job of every CronJob - status + full log-pattern analysis.
# Catches the "Completed but 'There were sync errors' inside" hidden failure mode.
if run_section cjlogs && [ "$LOGS_MODE" != "off" ]; then
  section cjlogs "last-job log analysis of every CronJob (patterns: panics, sync errors, fatals, dice skips)"
  for st in $STAGES; do
    collect_cj "$st"
    if [ ! -s "$TMPD/lastjob-$st.txt" ]; then
      warn "[$st] cjlogs: collected 0 jobs (API hiccup or empty namespace) - nothing scanned for $st"
      continue
    fi
    kcj "$st" "$TMPD/pods-$st.json" pods || warn "[$st] cjlogs: listing pods failed after 3 attempts - job->pod log mapping incomplete"
    # map job -> newest pod name + phase
    jq -r '.items[] | select(.metadata.labels["job-name"] != null) | "\(.metadata.labels["job-name"])|\(.metadata.name)|\(.status.phase)|\(.metadata.creationTimestamp)"' \
      "$TMPD/pods-$st.json" | sort -t'|' -k1,1 -k4,4 | awk -F'|' '{last[$1]=$2"|"$3} END{for (k in last) print k"|"last[k]}' > "$TMPD/jobpod-$st.txt"
    mkdir -p "$TMPD/logs-$st"
    : > "$TMPD/logjobs-$st.txt"
    while IFS='|' read -r cj job active succ fail start compl created; do
      [ -z "$cj" ] && continue
      if [ "$fail" -gt 0 ]; then
        if [ "${succ:-0}" -gt 0 ]; then
          note "[$st] CJ $cj: last job $job succeeded after $fail failed pod attempt(s)"
        elif [ "${active:-0}" -gt 0 ]; then
          warn "[$st] CJ $cj: last job $job still retrying (failed=$fail, active=$active)"
        else
          crit "[$st] CJ $cj: last job $job FAILED (failed=$fail, no success)"
        fi
      fi
      [ "$LOGS_MODE" = "failed" ] && [ "$fail" = "0" ] && continue
      pline="$(grep "^$job|" "$TMPD/jobpod-$st.txt" || true)"
      [ -z "$pline" ] && { ok "[$st] CJ $cj: last job $job has no pod (GC-ed) - no log to scan"; continue; }
      pod="$(echo "$pline" | cut -d'|' -f2)"
      echo "$cj|$job|$pod" >> "$TMPD/logjobs-$st.txt"
    done < "$TMPD/lastjob-$st.txt"
    njobs="$(wc -l < "$TMPD/logjobs-$st.txt" | tr -d ' ')"
    ok "[$st] scanning logs of $njobs last-jobs (tail $LOGS_TAIL each, ${LOGS_PAR}x parallel)"
    # parallel fetch
    export TMPD LOGS_TAIL
    while IFS='|' read -r cj job pod; do
      printf '%s\0' "$st|$cj|$pod"
    done < "$TMPD/logjobs-$st.txt" | xargs -0 -n1 -P "$LOGS_PAR" bash -c '
      IFS="|" read -r st cj pod <<< "$0"
      kubectl --context "$st" -n "devstats-$st" logs "$pod" --tail="$LOGS_TAIL" > "$TMPD/logs-$st/$cj.log" 2>/dev/null || true
    ' 2>/dev/null
    # scan
    while IFS='|' read -r cj job pod; do
      lf="$TMPD/logs-$st/$cj.log"
      [ -s "$lf" ] || { note "[$st] CJ $cj: empty/unreadable log ($pod)"; continue; }
      crits="$(grep -cE 'panic:|fatal error:|There were sync errors|Error updating git repos' "$lf" || true)"
      warns="$(grep -cE 'FATAL:|driver: bad connection|command failed|exit status [1-9]' "$lf" || true)"
      dice="$(grep -cE '^([0-9: -]+/devstats: )?Skipping #[0-9]+ ' "$lf" || true)"
      guard="$(grep -cE 'Running flag on .* set, exiting|Not all databases provisioned, pending: [0-9]+, exiting' "$lf" || true)"
      if [ "${guard:-0}" -gt 0 ]; then
        # overlap/provision-guard exit: 'There were sync errors' emitted by design when refusing to run
        # (another sync holds the running flag, or an affs-import/provisioning window cleared 'provisioned')
        se="$(grep -cE 'There were sync errors' "$lf" || true)"
        crits=$(( crits - se )); [ "$crits" -lt 0 ] && crits=0
        ok "[$st] CJ $cj: overlap/provision-guard exit (another sync or affs-import owns the DB) in last run"
      fi
      if [ "${crits:-0}" -gt 0 ]; then
        crit "[$st] CJ $cj: log has $crits critical error line(s); first: $(grep -m1 -E 'panic:|fatal error:|There were sync errors|Error updating git repos' "$lf" | head -c 220)"
      elif [ "${warns:-0}" -gt 0 ]; then
        warn "[$st] CJ $cj: log has $warns error-ish line(s); first: $(grep -m1 -E 'FATAL:|driver: bad connection|command failed|exit status [1-9]' "$lf" | head -c 220)"
      else
        ok "[$st] CJ $cj: log clean ($job)"
      fi
      [ "${dice:-0}" -gt 0 ] && ok "[$st] CJ $cj: sync_probabilty dice skip in last run ($(grep -m1 -E 'Skipping #[0-9]+' "$lf" | head -c 120))"
    done < "$TMPD/logjobs-$st.txt"
  done
fi

# -------------------------------------------------------------------------------------------------------- sync -----
# Per-project DB freshness (gha_last_computed) vs each project CronJob's own schedule + sevents_h coverage.
if run_section sync; then
  section sync "per-project sync freshness (gha_last_computed vs schedule) + dashboards coverage (sevents_h)"
  for st in $STAGES; do
    collect_cj "$st"
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary PG pod - skipping freshness"; continue; }
    # build project|db|interval list from sync CJs (devstats-<proj>, not affiliations/backups/import)
    : > "$TMPD/freshlist-$st.txt"
    while IFS='|' read -r name sched susp lastsched lastok created; do
      case "$name" in
        devstats-affiliations-*|devstats-backups|devstats-affiliations) continue;;
        devstats-*) proj="${name#devstats-}";;
        *) continue;;
      esac
      db="$proj"
      [ "$proj" = "kubernetes" ] && db="gha"
      [ "$proj" = "all" ] && db="allprj"
      echo "$db|$(sched_interval_h "$sched")" >> "$TMPD/freshlist-$st.txt"
    done < "$TMPD/cjsched-$st.txt"
    nf="$(wc -l < "$TMPD/freshlist-$st.txt" | tr -d ' ')"
    ok "[$st] checking freshness of $nf project DBs (single in-pod pass)"
    # generate in-pod script (avoids quoting pitfalls; runs read-only SELECTs)
    {
      echo 'while IFS="|" read -r db iv; do'
      echo "  v=\$(psql -U $PG_USER -d \"\$db\" -tAc 'select coalesce(extract(epoch from now() - max(dt))::bigint, -1) from gha_last_computed' 2>/dev/null </dev/null)"
      echo '  echo "$db|$iv|${v:-err}"'
      echo 'done <<EOF_LIST'
      cat "$TMPD/freshlist-$st.txt"
      echo 'EOF_LIST'
    } > "$TMPD/freshscript-$st.sh"
    pg_script "$st" "$p" < "$TMPD/freshscript-$st.sh" > "$TMPD/freshout-$st.txt"
    while IFS='|' read -r db iv secs; do
      [ -z "$db" ] && continue
      case "$secs" in ''|err|*[!0-9-]*) warn "[$st] $db: cannot read gha_last_computed"; continue;; esac
      [ "$secs" = "-1" ] && { if provisioning_db "$st" "$db"; then note "[$st] $db: gha_last_computed is empty (provisioning in progress)"; else warn "[$st] $db: gha_last_computed is empty"; fi; continue; }
      h=$((secs/3600))
      if [ "$iv" -le 6 ]; then w=$FRESH_6H_WARN; c=$FRESH_6H_CRIT
      elif [ "$iv" -le 24 ]; then w=$FRESH_DAILY_WARN; c=$FRESH_DAILY_CRIT
      else w=$FRESH_MONTHLY_WARN; c=$((FRESH_MONTHLY_WARN*2)); fi
      if [ "$h" -ge "$w" ] && provisioning_db "$st" "$db"; then note "[$st] $db sync stale: last computed $(hfmt $h) ago (cadence ${iv}h) - provisioning/merge in progress"
      elif [ "$h" -ge "$c" ]; then crit "[$st] $db sync STALE: last computed $(hfmt $h) ago (cadence ${iv}h)"
      elif [ "$h" -ge "$w" ]; then warn "[$st] $db sync stale: last computed $(hfmt $h) ago (cadence ${iv}h)"
      else ok "[$st] $db fresh: $(hfmt $h) ago (cadence ${iv}h)"; fi
    done < "$TMPD/freshout-$st.txt"
    # sevents_h coverage for the two dashboard-critical DBs (prod only has them)
    if [ "$st" = "prod" ]; then
      {
        echo "for db in allprj gha; do"
        echo "  v=\$(psql -U $PG_USER -d \"\$db\" -tAc 'select coalesce(extract(epoch from now() - max(time))::bigint, -1) from sevents_h' 2>/dev/null </dev/null)"
        echo '  echo "$db|${v:-err}"'
        echo "done"
      } | pg_script "$st" "$p" > "$TMPD/sevents-$st.txt"
      while IFS='|' read -r db secs; do
        case "$secs" in ''|err|*[!0-9-]*) note "[$st] $db: no sevents_h readable"; continue;; esac
        h=$((secs/3600))
        if [ "$h" -ge "$SEVENTS_WARN" ] && provisioning_db "$st" "$db"; then note "[$st] $db dashboards data (sevents_h) ends $(hfmt $h) ago - merge/reinit in progress"
        elif [ "$h" -ge "$SEVENTS_WARN" ]; then warn "[$st] $db dashboards data (sevents_h) ends $(hfmt $h) ago"
        else ok "[$st] $db dashboards data (sevents_h) current to $(hfmt $h) ago"; fi
      done < "$TMPD/sevents-$st.txt"
    fi
  done
fi

# ----------------------------------------------------------------------------------------------------- periods -----
# Deterministic TSDB periods: calc_metric writes a success marker into gha_computed ('<proj>/<file>.sql <series> <period>',
# dt = sync hour) for every metric/period it finishes; gha2db_sync recomputes d/w/m/q/y on the first sync after the calendar
# boundary and whenever the marker of the current period is missing. Invariant probed here per DB and period class:
# markers existed before the current period started AND the DB was synced after that start => a marker of that class exists.
if run_section periods; then
  section periods "deterministic TSDB periods: gha_computed success markers per period class since the last boundary"
  for st in $STAGES; do
    collect_cj "$st"
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary PG pod - skipping periods"; continue; }
    : > "$TMPD/perlist-$st.txt"
    while IFS='|' read -r name sched susp lastsched lastok created; do
      case "$name" in
        devstats-affiliations-*|devstats-backups|devstats-affiliations) continue;;
        devstats-*) proj="${name#devstats-}";;
        *) continue;;
      esac
      db="$proj"
      [ "$proj" = "kubernetes" ] && db="gha"
      [ "$proj" = "all" ] && db="allprj"
      archived_db "$db" && continue
      echo "$db" >> "$TMPD/perlist-$st.txt"
    done < "$TMPD/cjsched-$st.txt"
    q="with m as (select split_part(metric, ' ', 3) p, dt from gha_computed where metric like '% % %') select coalesce(to_char(max(dt), 'YYYY-MM-DD HH24:MI'), '-') || '|' || count(*)"
    for c in d w m q y; do
      case "$c" in d) tr_=day;; w) tr_=week;; m) tr_=month;; q) tr_=quarter;; y) tr_=year;; esac
      q="$q || '|' || coalesce(bool_or(dt < date_trunc('$tr_', now() at time zone 'UTC')) and max(dt) >= date_trunc('$tr_', now() at time zone 'UTC'), false)::int || coalesce(bool_or(p like '$c%' and dt >= date_trunc('$tr_', now() at time zone 'UTC')), false)::int"
    done
    q="$q from m"
    {
      echo 'while read -r db; do'
      echo "  v=\$(psql -U $PG_USER -d \"\$db\" -tAc \"$q\" 2>/dev/null </dev/null)"
      echo '  echo "$db|${v:-err}"'
      echo 'done <<EOF_LIST'
      cat "$TMPD/perlist-$st.txt"
      echo 'EOF_LIST'
    } > "$TMPD/perscript-$st.sh"
    pg_script "$st" "$p" < "$TMPD/perscript-$st.sh" > "$TMPD/perout-$st.txt"
    good=0; nomark=0; nomark_dbs=""
    while IFS='|' read -r db last total fd fw fm fq fy; do
      [ -z "$db" ] && continue
      case "$total" in ''|err|*[!0-9]*) warn "[$st] $db: cannot read gha_computed period markers"; continue;; esac
      [ "$total" = "0" ] && { nomark=$((nomark+1)); nomark_dbs="$nomark_dbs $db"; continue; }
      bad=""; done_=""
      for pair in "d:$fd" "w:$fw" "m:$fm" "q:$fq" "y:$fy"; do
        case "${pair#*:}" in
          10) bad="$bad ${pair%%:*}";;
          ?1) done_="$done_ ${pair%%:*}";;
        esac
      done
      if [ -n "$bad" ]; then warn "[$st] $db: period class(es)$bad due since the last boundary (DB synced after it) but no success marker - calc_metric failed or the period was skipped"
      else good=$((good+1)); ok "[$st] $db: period markers consistent (last $last, $total rows, computed in the current period:${done_:- none yet})"; fi
    done < "$TMPD/perout-$st.txt"
    [ "$nomark" -gt 0 ] && note "[$st] $nomark DBs without period markers in gha_computed yet (image without deterministic periods, or not synced since):$(echo "$nomark_dbs" | tr ' ' '\n' | sed '/^$/d' | head -8 | paste -sd' ' -)$([ "$nomark" -gt 8 ] && echo ' ...')"
    ok "[$st] $good DBs with consistent period markers, $nomark without markers yet"
  done
fi

# -------------------------------------------------------------------------------------------------------- affs -----
if run_section affs; then
  section affs "shared affiliations import + per-project monthly affiliations CJs"
  for st in $STAGES; do
    collect_cj "$st"
    # shared import (prod: devstats-affiliations-import, daily)
    line="$(grep '^devstats-affiliations-import|' "$TMPD/cjsched-$st.txt" || true)"
    if [ -n "$line" ]; then
      lastok="$(echo "$line" | cut -d'|' -f5)"
      created="$(echo "$line" | cut -d'|' -f6)"
      if [ -n "$lastok" ]; then
        a=$(age_h "$(iso2epoch "$lastok")")
        if [ "$a" -gt 51 ]; then warn "[$st] affiliations-import last SUCCESS $(hfmt $a) ago"; else ok "[$st] affiliations-import last success $(hfmt $a) ago"; fi
      elif [ "$(age_h "$(iso2epoch "$created")")" -gt 26 ]; then
        warn "[$st] affiliations-import never succeeded although CJ is $(hfmt $(age_h "$(iso2epoch "$created")")) old"
      else
        ok "[$st] affiliations-import not due yet"
      fi
    fi
    # per-project affiliations: monthly - check lastSuccessfulTime < 35d
    stale=0; total=0
    while IFS='|' read -r name sched susp lastsched lastok created; do
      case "$name" in devstats-affiliations-import|devstats-affiliations) continue;; devstats-affiliations-*) ;; *) continue;; esac
      total=$((total+1))
      proj="${name#devstats-affiliations-}"
      if [ -n "$lastok" ]; then
        a=$(age_h "$(iso2epoch "$lastok")")
        if [ "$a" -gt "$FRESH_MONTHLY_WARN" ]; then stale=$((stale+1)); warn "[$st] affiliations-$proj last success $(hfmt $a) ago (> $(hfmt $FRESH_MONTHLY_WARN))"; else ok "[$st] affiliations-$proj $(hfmt $a) ago"; fi
      else
        cage=$(age_h "$(iso2epoch "$created")")
        if [ "$cage" -gt "$FRESH_MONTHLY_WARN" ]; then
          stale=$((stale+1)); warn "[$st] affiliations-$proj NEVER succeeded although CJ is $(hfmt $cage) old"
        else
          ok "[$st] affiliations-$proj not due yet (CJ $(hfmt $cage) old, monthly)"
        fi
      fi
    done < "$TMPD/cjsched-$st.txt"
    [ "$total" -gt 0 ] && ok "[$st] per-project affiliations CJs checked: $total (stale: $stale)"
  done
fi

# ------------------------------------------------------------------------------------------------------- flags -----
if run_section flags; then
  section flags "provisioned/devstats_running/locks/deadlocks/blocked-sessions/1600-column-slots (devstats-flags-report.sh)"
  if [ -x devel/devstats-flags-report.sh ]; then
    for st in $STAGES; do
      out="$TMPD/flags-$st.txt"
      if DEBUG=0 ./devel/devstats-flags-report.sh "$st" > "$out" 2>&1; then
        ok "[$st] flags report: OK ($(grep -c '' "$out") lines)"
      else
        rc=$?
        missp="$(awk '/DBs missing .provisioned./{f=1;next} /^$|^==/{f=0} f && /^  - /{printf "%s ", $2}' "$out")"
        # a monthly affiliations import (devel/affiliations flow) sets affs_lock_<db> on the devstats DB, clears the
        # project's 'provisioned' flag for the duration of the import and re-sets it at the end -> a DB without
        # 'provisioned' whose affs_lock_<db> is currently held is a transient, expected state, not a CRIT
        affs_dbs=""; explained=""; provd=""; unexplained=""
        if [ -n "$missp" ]; then
          p="${PRIMARY[$st]:-$(primary_pod "$st")}"
          [ -n "$p" ] && affs_dbs="$(printf 'psql -U %s -d devstats -tA -c "select substr(metric, 11) from gha_computed where metric like %s"\n' "$PG_USER" "'affs_lock_%'" | pg_script "$st" "$p" | tr '\n' ' ')"
          for mdb in $missp; do
            if provisioning_db "$st" "$mdb"; then provd="$provd$mdb "; continue; fi
            case " $affs_dbs " in *" $mdb "*) explained="$explained$mdb ";; *) unexplained="$unexplained$mdb ";; esac
          done
        fi
        nreasons="$(sed -n '/^NOT OK/,$p' "$out" | grep -cE '^ *- ' || true)"
        if [ -n "$explained$provd" ] && [ -z "$unexplained" ] && [ "${nreasons:-0}" -eq 1 ]; then
          [ -n "$explained" ] && note "[$st] flags report: $(echo $explained | wc -w | tr -d ' ') DB(s) without 'provisioned' while their affiliations import holds affs_lock_<db> (transient, re-set at the end of the import): ${explained% }"
          [ -n "$provd" ] && note "[$st] flags report: $(echo $provd | wc -w | tr -d ' ') DB(s) without 'provisioned' while being provisioned/merged (healthy provision/bootstrap pod - see provisioning section): ${provd% }"
        else
          flags_summary="$(sed -n '/^NOT OK/,$p' "$out")"
          [ -n "$flags_summary" ] || flags_summary="$(cat "$out")"
          crit "[$st] flags report NOT OK (rc=$rc): $(printf '%s\n' "${flags_summary:-no diagnostic output}" | tr '\n' '; ')${unexplained:+ [missing provisioned: ${unexplained% }]}${explained:+ [missing provisioned but affiliations import in progress: ${explained% }]}${provd:+ [missing provisioned but provisioning/merge in progress: ${provd% }]}"
        fi
      fi
      [ "$VERBOSE" = "1" ] && sed 's/^/      | /' "$out" | tail -40
    done
  else
    warn "devel/devstats-flags-report.sh not found/executable - flags checks skipped (run from devstats repo root)"
  fi
fi

# ------------------------------------------------------------------------------------------------------ dblogs -----
# deep scan of gha_logs (devstats DB) for every error class observed so far + devstats/affiliations DB sanity
if run_section dblogs; then
  section dblogs "gha_logs error-class scan ($DBLOGS_DESC) + devstats gha_computed/gha_locks + affiliations DB deep sanity"
  for st in $STAGES; do
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary PG pod - dblogs skipped"; continue; }
    f="$TMPD/dblogs-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "with w0 as ("
      echo "  select proj, prog, dt, run_dt, msg,"
      echo "    case"
      echo "      when msg like 'changed issue title:%' then null"  # ghapi2db echoes user-authored titles (may contain 'context deadline exceeded', 'error', ...)
      echo "      when prog = 'import_affs' and ${AFFS_CHANGES_PRED} then null"
      # ghapi2db: a repository renamed on GitHub to a name the project does not track (listed per repository below);
      # columns: a series table at its column slots threshold that could not be rebuilt (the reason may quote a PG error)
      echo "      when msg like '%WARNING: repo % was renamed to % which is not tracked by project %' then 'repo_renamed'"
      echo "      when msg like '%Warning: cannot compact % table (%' then 'compact_failed'"
      echo "      when msg like '%Compacted % table: % rows, % attribute slots%' then 'compacted'"
      # gha2db / ghapi2db: commit id columns of a database created with varchar(40) widened to varchar(64) (git
      # repositories with SHA-256 object ids), or not widened (the reason may quote a PG error)
      echo "      when msg like '%Warning: cannot widen commit id column(s) of % table to varchar(%' or msg like '%Warning: cannot check the commit id columns:%' then 'commit_ids_not_widened'"
      echo "      when msg like 'Widened commit id column(s) of % table to varchar(%' then 'commit_ids_widened'"
      echo "      when msg like '%panic:%' or msg like '%fatal error:%' or msg like '%stacktrace:%' or msg like '%Stacktrace:%' or msg like '%Error(time=%' then 'panic'"
      echo "      when msg like '%There were sync errors%' then 'sync_errors'"
      echo "      when msg like '%Error updating git repos%' then 'git_repos_error'"
      echo "      when msg like '%Error executing ghapi2db%' then 'ghapi2db_error'"
      # ghapi2db tries a failed GitHub API call again (HTTP 5xx, 401, no answer; an events feed page answered with
      # 502 or 504 is asked for again in smaller pages); a call given up after all tries is named in the last line of
      # the run (exit status 3), the tries themselves are no problem
      echo "      when msg like 'ghapi2db: % GitHub API call(s) failed after all retries%' then 'ghapi2db_lost'"
      echo "      when msg like 'Recovered (%) for % after % retries' or msg like '%: recovered after % retries' then 'ghapi2db_recovered'"
      echo "      when prog = 'ghapi2db' and (msg like 'Server Error (%' or msg like 'Network error (%' or msg like 'API error (%' or msg like '%: status %, retry %/%' or msg like '%: error: %, retry %/%' or msg like '%: status %, asking for % events per page') then 'ghapi2db_retry'"
      echo "      when msg like '%Error executing reconcile_dbs%' then 'reconcile_dbs_error'"
      echo "      when msg like '%Error running git_commits.sh%' or msg like '%git_commits.sh error%' then 'git_commits_error'"
      echo "      when msg like '%Error committing transaction%' then 'tx_commit_error'"
      echo "      when msg like '%Failing batch insert%' or msg like '%Failed sql%' or msg like '%Failed command%' or msg like '%Failing values%' then 'sql_fail'"
      echo "      when msg like '%PqError: code=%' then 'pq_error'"
      echo "      when msg like '%driver: bad connection%' then 'bad_connection'"
      echo "      when msg like '%too many connections%' or msg like '%too_many_connections%' then 'too_many_connections'"
      echo "      when msg like '%cannot_connect_now%' or msg like '%DB shutting down%' then 'db_shutdown'"
      echo "      when msg like '%cannot assign requested address%' then 'addr_exhaustion'"
      echo "      when msg like '%deadlock detected%' then 'deadlock'"
      echo "      when msg like '%connection refused%' or msg like '%connection reset%' then 'connection_refused_reset'"
      echo "      when msg like '%context deadline exceeded%' then 'context_deadline'"
      echo "      when msg like '%FATAL:%' then 'pg_fatal'"
      echo "      when (msg like '%API limit reached%' or msg like '%abuse detected%' or msg ilike '%rate limit%') and (msg like '%abort%' or msg like '%want to wait%') then 'gh_api_abort'"
      echo "      when msg like '%API limit reached%' or msg like '%abuse detected%' or msg ilike '%rate limit%' or msg like '%GetRateLimit call failed%' then 'gh_rate_limit'"
      echo "      when msg like '%timeout signal after%' then 'timeout_kill'"
      echo "      when msg like '%Failed to clear running flag%' then 'flag_clear_fail'"
      echo "      when msg like '%Missing provisioned flag%' or msg like '%Not all databases provisioned%' then 'provision_guard'"
      echo "      when msg like '%cannot check running flag%' or msg like '%cannot set running flag%' then 'flag_missing'"
      echo "      when msg like '%Running flag on%set, exiting%' or msg like '%instance is running, PID file%' then 'overlap_guard'"
      echo "      when msg like '%Skipping #%' then 'dice_skip'"
      echo "      when msg like '%Metric returned no data%' then 'metric_no_data'"
      echo "      when msg like '%Cannot unmarshal%' or msg like '%Unmarshal failed%' or msg like '%Error http.Get%' then 'http_json_error'"
      echo "      when (msg like '%hash id%' or msg like '%orphan event id%') and msg like '%conflict%' then 'data_conflict'"
      echo "      when msg like '%Error (non fatal)%' or msg like '%(ignored)%' or msg like '%non fatal, exiting 0%' then 'nonfatal_error'"
      echo "      when msg like '%Warning:%' or msg like '%warning:%' then 'go_warning'"
      echo "      when msg like '%gitListCommits failed%' then 'git_noise'"
      echo "      when msg like '%exit status%' then 'exit_status'"
      echo "      when msg ilike '%error%' and msg not ilike '%0 errors%' and msg not ilike '%errors=0%' then 'generic_error'"
      echo "    end as class"
      echo "  from gha_logs where ${DBLOGS_PRED}"
      echo "), w1 as ("
      echo "  select * from w0 where class is not null"
      echo "), w as ("
      echo "  select proj, prog, dt, run_dt, msg,"
      echo "    case when class = 'sync_errors' and exists (select 1 from w1 g where g.run_dt = w1.run_dt and g.prog = w1.prog"
      echo "      and coalesce(g.proj, '') = coalesce(w1.proj, '') and g.class in ('provision_guard', 'overlap_guard'))"
      echo "      then 'sync_errors_guard' else class end as class"
      echo "  from w1"
      echo ")"
      echo "select 'cnt', class, cnt, mn, mx, projs, sample from ("
      echo "  select class,"
      echo "    count(*) over (partition by class) as cnt,"
      echo "    to_char(min(dt) over (partition by class), 'YYYY-MM-DD HH24:MI:SS') as mn,"
      echo "    to_char(max(dt) over (partition by class), 'YYYY-MM-DD HH24:MI:SS') as mx,"
      echo "    proj || ' @ ' || to_char(dt, 'YYYY-MM-DD HH24:MI:SS') || ': ' || left(replace(msg, E'\n', ' '), 180) as sample,"
      echo "    row_number() over (partition by class order by dt desc) as rn"
      echo "  from w where class is not null"
      echo ") x join (select class, string_agg(distinct proj, ' ') as projs from w group by class) y using (class) where rn = 1;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f" || true
    # counts per class -> severity (row: cnt|class|N|firstdt|lastdt|projs|sample)
    while IFS='|' read -r tag class cntv firstdt lastdt projs smp; do
      [ "$tag" = "cnt" ] || continue
      span="between $firstdt and $lastdt"
      case "$class" in
        panic)                    crit "[$st] gha_logs: $cntv panic/stacktrace/fatal-error line(s), $span; sample: $smp";;
        sync_errors)              warn "[$st] gha_logs: $cntv 'There were sync errors' line(s), $span; sample: $smp";;
        sync_errors_guard)        note "[$st] gha_logs: $cntv 'There were sync errors' line(s) from provision/overlap-guard exits (by design: nothing ran), $span; sample: $smp";;
        git_repos_error)          warn "[$st] gha_logs: $cntv git-repos update error(s), $span; sample: $smp";;
        ghapi2db_error)           warn "[$st] gha_logs: $cntv ghapi2db execution error(s), $span; sample: $smp";;
        ghapi2db_lost)            warn "[$st] gha_logs: $cntv ghapi2db run(s) gave up GitHub API calls after all retries (the run and the sync went on, the data of those calls may be incomplete), $span; sample: $smp";;
        ghapi2db_recovered)       ok "[$st] gha_logs: $cntv GitHub API call(s) recovered by a ghapi2db retry, $span";;
        ghapi2db_retry)           ok "[$st] gha_logs: $cntv ghapi2db line(s) about a failed try of a GitHub API call (tried again; calls given up are reported separately), $span";;
        reconcile_dbs_error)      warn "[$st] gha_logs: $cntv reconcile_dbs execution error(s), $span; sample: $smp";;
        git_commits_error)        warn "[$st] gha_logs: $cntv git_commits.sh error(s), $span; sample: $smp";;
        tx_commit_error)          warn "[$st] gha_logs: $cntv transaction commit error(s), $span; sample: $smp";;
        sql_fail)                 warn "[$st] gha_logs: $cntv failed SQL/batch-insert/command line(s), $span; sample: $smp";;
        pq_error)                 warn "[$st] gha_logs: $cntv PqError line(s), $span; sample: $smp";;
        bad_connection)           warn "[$st] gha_logs: $cntv 'driver: bad connection' line(s), $span; sample: $smp";;
        too_many_connections)     warn "[$st] gha_logs: $cntv 'too many connections' line(s), $span; sample: $smp";;
        db_shutdown)              warn "[$st] gha_logs: $cntv DB-shutting-down line(s), $span; sample: $smp";;
        addr_exhaustion)          warn "[$st] gha_logs: $cntv 'cannot assign requested address' line(s) (ephemeral port/conn exhaustion), $span; sample: $smp";;
        deadlock)                 warn "[$st] gha_logs: $cntv deadlock(s) detected, $span; sample: $smp";;
        connection_refused_reset) warn "[$st] gha_logs: $cntv connection refused/reset line(s), $span; sample: $smp";;
        context_deadline)         warn "[$st] gha_logs: $cntv context-deadline-exceeded line(s), $span; sample: $smp";;
        pg_fatal)                 warn "[$st] gha_logs: $cntv PG FATAL line(s), $span; sample: $smp";;
        gh_api_abort)             warn "[$st] gha_logs: $cntv GitHub-API abort(s) (tokens fully exhausted, gave up), $span; sample: $smp";;
        gh_rate_limit)            ok "[$st] gha_logs: $cntv GitHub abuse/rate-limit line(s) (self-healing token switch/waits), $span";;
        timeout_kill)             warn "[$st] gha_logs: $cntv program-timeout kill(s) ('timeout signal after'), $span; sample: $smp";;
        flag_clear_fail)          warn "[$st] gha_logs: $cntv running-flag clear failure(s), $span; sample: $smp";;
        provision_guard)          ok "[$st] gha_logs: $cntv provision-guard line(s) (benign: affs-import/provisioning window; flags section checks current state), $span";;
        flag_missing)             warn "[$st] gha_logs: $cntv running-flag check/set problem line(s), $span; sample: $smp";;
        overlap_guard)            ok "[$st] gha_logs: $cntv overlap-guard exit(s) (benign: sync already running), $span";;
        dice_skip)                ok "[$st] gha_logs: $cntv sync_probabilty dice skip(s), $span";;
        metric_no_data)           ok "[$st] gha_logs: $cntv 'Metric returned no data' line(s) (usually benign), $span";;
        http_json_error)
          if all_provisioning "$st" $projs; then note "[$st] gha_logs: $cntv HTTP-get/JSON-unmarshal error(s) only from project(s) being provisioned ($projs; gha2db retries them, an exhausted retry chain shows up as panic), $span"
          else warn "[$st] gha_logs: $cntv HTTP-get/JSON-unmarshal error(s), $span; sample: $smp"; fi;;
        data_conflict)            note "[$st] gha_logs: $cntv artificial/orphan event id conflict(s) (skipped rows), $span";;
        nonfatal_error)           note "[$st] gha_logs: $cntv explicitly non-fatal/ignored error line(s), $span";;
        repo_renamed)             : ;;  # reported per repository below
        compact_failed)           warn "[$st] gha_logs: $cntv 'cannot compact' line(s): the columns tool could not rebuild a series table that reached its column slots threshold (GHA2DB_COLUMNS_COMPACT_SLOTS), $span; sample: $smp";;
        compacted)                note "[$st] gha_logs: $cntv series table rebuild(s) by the columns tool (column slots threshold reached, dropped slots reclaimed), $span; sample: $smp";;
        commit_ids_not_widened)   warn "[$st] gha_logs: $cntv 'cannot widen commit id column(s)' line(s): gha2db/ghapi2db could not widen varchar(40) commit id columns to varchar(64), 64 character ids (SHA-256 git repositories) cannot be stored until a later run or util_sql/modify_data_14.sql does it, $span; sample: $smp";;
        commit_ids_widened)       note "[$st] gha_logs: $cntv commit id column widening(s) to varchar(64) by gha2db/ghapi2db (once per table of a database created before, catalog change only), $span; sample: $smp";;
        go_warning)               note "[$st] gha_logs: $cntv 'Warning:' line(s) (mixed benign classes), $span";;
        git_noise)                ok "[$st] gha_logs: $cntv gitListCommits-failed line(s) (normal git noise), $span";;
        exit_status)              warn "[$st] gha_logs: $cntv 'exit status' line(s), $span; sample: $smp";;
        generic_error)            note "[$st] gha_logs: $cntv other error-ish line(s), $span; sample: $smp";;
      esac
    done < <(grep '^cnt|' "$f" || true)
    grep -q '^cnt|' "$f" || ok "[$st] gha_logs: no error-class matches ($DBLOGS_DESC)"
    ok "[$st] gha_logs error-class scan done ($DBLOGS_DESC)"
    # ghapi2db: repositories renamed on GitHub to a name the project configuration does not track. ghapi2db stores
    # their data under the new name and warns once per sync until projects.yaml covers or excludes the name; a
    # warning the project's latest sync (its newest heartbeat line) no longer prints is fixed -> NOTE, not WARN
    f1r="$TMPD/dblogs-renames-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "with r as ("
      echo "  select proj, dt, regexp_match(msg, 'WARNING: repo (\\S+) was renamed to (\\S+) \\(id ([0-9]+)\\) which is not tracked by project') as m"
      echo "  from gha_logs where ${DBLOGS_PRED} and msg like '%WARNING: repo % was renamed to % which is not tracked by project %'"
      echo "), hb as ("
      echo "  select proj, max(dt) as last_hb from gha_logs"
      echo "  where ${DBLOGS_PRED} and msg like '%ghapi2db heartbeat: % repos in % GraphQL queries%' group by proj"
      echo ")"
      echo "select 'ren', r.proj, r.m[1], r.m[2], r.m[3], to_char(min(r.dt), 'YYYY-MM-DD HH24:MI:SS'), to_char(max(r.dt), 'YYYY-MM-DD HH24:MI:SS'),"
      echo "  case when max(r.dt) >= coalesce((select last_hb from hb where hb.proj = r.proj), max(r.dt)) - interval '10 minutes' then 't' else 'f' end"
      echo "from r where r.m is not null group by r.proj, r.m[1], r.m[2], r.m[3] order by r.proj, r.m[2];"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f1r" || true
    ren_active=""; ren_gone=""; n_ren_active=0; n_ren_gone=0
    while IFS='|' read -r tag rproj rold rnew rid rfirst rlast ractive; do
      [ "$tag" = "ren" ] || continue
      if [ "$ractive" = "t" ]; then
        n_ren_active=$((n_ren_active+1)); ren_active="$ren_active $rproj: $rold -> $rnew (id $rid, first seen $rfirst);"
      else
        n_ren_gone=$((n_ren_gone+1)); ren_gone="$ren_gone $rproj: $rold -> $rnew (last seen $rlast);"
      fi
    done < "$f1r"
    # one entry per rename makes both lists very long: they are printed only with VERBOSE=1 (DEBUG=1 sets it)
    if [ "$VERBOSE" = "1" ]; then
      ren_active=":$ren_active"; ren_gone=":$ren_gone"
    else
      ren_active="; VERBOSE=1 ONLY=dblogs lists them"; ren_gone="$ren_active"
    fi
    [ "$n_ren_active" -gt 0 ] && warn "[$st] ghapi2db: $n_ren_active repository rename(s) to a name the project configuration does not track (data is stored under the new name, gha2db does not ingest it: cover or exclude it in projects.yaml)$ren_active"
    [ "$n_ren_gone" -gt 0 ] && note "[$st] ghapi2db: $n_ren_gone repository rename warning(s) seen earlier are gone from the project's latest sync (configuration updated)$ren_gone"
    [ "$n_ren_active" -eq 0 ] && [ "$n_ren_gone" -eq 0 ] && ok "[$st] ghapi2db: no untracked repository renames reported ($DBLOGS_DESC)"
    # devstats DB gha_computed flags/locks ages
    f2="$TMPD/dblogs-computed-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "select metric, extract(epoch from now() - dt)::bigint from gha_computed order by metric;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f2" || true
    while IFS='|' read -r metric agesec; do
      [ -z "$metric" ] && continue
      ah=$(( ${agesec:-0} / 3600 ))
      case "$metric" in
        giant_lock) [ "$ah" -ge 12 ] && warn "[$st] devstats.gha_computed: giant_lock present for $(hfmt $ah) (stuck?)" || note "[$st] devstats.gha_computed: giant_lock present ($(hfmt $ah) old)";;
        devstats_running) note "[$st] devstats.gha_computed: devstats_running flag present ($(hfmt $ah) old)";;
        *) ok "[$st] devstats.gha_computed: $metric ($(hfmt $ah) old)";;
      esac
    done < "$f2"
    [ -s "$f2" ] || ok "[$st] devstats.gha_computed: no flags/locks present"
    # devstats DB gha_locks (owned locks; flags-report covers orphan owners, here we check ages)
    f2b="$TMPD/dblogs-locks-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "select name, owner, extract(epoch from now() - dt)::bigint from gha_locks order by dt;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f2b" || true
    if [ -s "$f2b" ]; then
      while IFS='|' read -r lname lowner lagesec; do
        [ -z "$lname" ] && continue
        lh=$(( ${lagesec:-0} / 3600 ))
        [ "$lh" -ge 12 ] && warn "[$st] devstats.gha_locks: lock '$lname' owned by '$lowner' held $(hfmt $lh) (stuck?)" || note "[$st] devstats.gha_locks: lock '$lname' owned by '$lowner' ($(hfmt $lh) old)"
      done < "$f2b"
    else
      ok "[$st] devstats.gha_locks: no lock rows"
    fi
    # shared affiliations import freshness (gha_logs prog=import_affs)
    f3="$TMPD/dblogs-impaffs-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "select coalesce(extract(epoch from now() - max(dt))::bigint, -1),"
      echo "       count(*) filter (where msg ilike '%error%' and msg not ilike '%0 errors%' and not ${AFFS_CHANGES_PRED} and ${DBLOGS_PRED})"
      echo "from gha_logs where prog = 'import_affs';"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f3" || true
    IFS='|' read -r impage imperrs < "$f3" || true
    if [ "${impage:--1}" = "-1" ]; then
      note "[$st] no import_affs activity in gha_logs at all"
    else
      ih=$(( impage / 3600 ))
      [ "$ih" -gt "$IMPORT_AFFS_WARN" ] && warn "[$st] shared affiliations import: last gha_logs activity $(hfmt $ih) ago (> ${IMPORT_AFFS_WARN}h)" || ok "[$st] shared affiliations import active $(hfmt $ih) ago"
      [ "${imperrs:-0}" -gt 0 ] && warn "[$st] shared affiliations import: $imperrs error line(s) ($DBLOGS_DESC)" || ok "[$st] shared affiliations import: no errors ($DBLOGS_DESC)"
    fi
    # affiliations DB deep sanity: all 12 tables + referential/temporal/duplicate checks
    f4="$TMPD/dblogs-affdb-$st.txt"
    {
      echo "psql -U $PG_USER -d affiliations -tA -F'|' <<'SQL' 2>/dev/null"
      echo "select 'core:gha_actors', count(*) from gha_actors"
      echo "union all select 'core:gha_actors_affiliations', count(*) from gha_actors_affiliations"
      echo "union all select 'core:gha_actors_emails', count(*) from gha_actors_emails"
      echo "union all select 'core:gha_actors_names', count(*) from gha_actors_names"
      echo "union all select 'core:gha_companies', count(*) from gha_companies"
      echo "union all select 'core:gha_countries', count(*) from gha_countries"
      echo "union all select 'core:gha_imported_shas', count(*) from gha_imported_shas"
      echo "union all select 'aux:gha_bot_logins', count(*) from gha_bot_logins"
      echo "union all select 'aux:gha_map_actor_email', count(*) from gha_map_actor_email"
      echo "union all select 'aux:gha_map_id_to_login', count(*) from gha_map_id_to_login"
      echo "union all select 'aux:gha_map_login_to_id', count(*) from gha_map_login_to_id"
      echo "union all select 'aux:gha_map_name_to_login', count(*) from gha_map_name_to_login;"
      echo "select 'chk:dup_affs', count(*) from (select actor_id, company_name, dt_from, count(*) from gha_actors_affiliations group by 1,2,3 having count(*) > 1) x;"
      echo "select 'chk:null_company', count(*) from gha_actors_affiliations where company_name is null or company_name = '';"
      echo "select 'chk:bad_date_range', count(*) from gha_actors_affiliations where dt_from >= dt_to;"
      echo "select 'chk:dangling_affs', count(*) from gha_actors_affiliations a where not exists (select 1 from gha_actors t where t.id = a.actor_id);"
      echo "select 'chk:dangling_emails', count(*) from gha_actors_emails e where not exists (select 1 from gha_actors t where t.id = e.actor_id);"
      echo "select 'chk:dangling_names', count(*) from gha_actors_names n where not exists (select 1 from gha_actors t where t.id = n.actor_id);"
      echo "select 'chk:empty_login_actors', count(*) from gha_actors where login is null or login = '';"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f4" || true
    if ! grep -q '|' "$f4"; then
      note "[$st] affiliations DB not present/accessible - skipped"
    else
      while IFS='|' read -r tbl cntv; do
        [ -z "$tbl" ] && continue
        case "$tbl" in
          chk:dup_affs)           [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv duplicated (actor,company,dt_from) affiliation row(s)" || ok "[$st] affiliations DB: no duplicated affiliation rows";;
          chk:null_company)       [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv affiliation row(s) with NULL/empty company" || ok "[$st] affiliations DB: no NULL/empty company affiliations";;
          chk:bad_date_range)     [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv affiliation row(s) with dt_from >= dt_to" || ok "[$st] affiliations DB: all affiliation date ranges sane";;
          chk:dangling_affs)      [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv affiliation row(s) referencing missing actor" || ok "[$st] affiliations DB: no dangling affiliations";;
          chk:dangling_emails)    [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv email row(s) referencing missing actor" || ok "[$st] affiliations DB: no dangling emails";;
          chk:dangling_names)     [ "${cntv:-0}" -gt 0 ] && warn "[$st] affiliations DB: $cntv name row(s) referencing missing actor" || ok "[$st] affiliations DB: no dangling names";;
          chk:empty_login_actors) [ "${cntv:-0}" -gt 0 ] && note "[$st] affiliations DB: $cntv actor(s) with NULL/empty login" || ok "[$st] affiliations DB: no empty-login actors";;
          core:*)                 [ "${cntv:-0}" -eq 0 ] && crit "[$st] affiliations DB: core table ${tbl#core:} is EMPTY" || ok "[$st] affiliations DB: ${tbl#core:} rows: $cntv";;
          aux:*)                  [ "${cntv:-0}" -eq 0 ] && warn "[$st] affiliations DB: aux table ${tbl#aux:} is empty" || ok "[$st] affiliations DB: ${tbl#aux:} rows: $cntv";;
        esac
      done < "$f4"
    fi
  done
fi

# ---------------------------------------------------------------------------------------------------- eventids -----
# Native event id bands (devstatscode eventid.go / rust eventid.rs): since EVENT_ID_BAND_EPOCH every native event
# (gha2db archives + ghapi2db repo events feed) is stored as `GitHub id + band*10^12` (band 1: issues/PRs/comments/...,
# band 2: PushEvent/CreateEvent/DeleteEvent), so GitHub's restarted/parallel id sequences cannot collide with 2011-2025
# ids. Probes (per project DB, last EVENT_ID_DAYS days of created_at, only rows at/after the epoch):
#   raw_after  - natives (0 < id < 10^12) created at/after the epoch: an image without the rule still writes (straggler
#                -> the same event may exist twice: raw here, banded elsewhere) -> CRIT
#   mismatch   - banded rows whose band disagrees with the type rule (Go/Rust rule drift) -> CRIT
#   banded     - banded natives since the epoch; 0 = no new events at all: counted in one OK line, or a NOTE when the
#                DB's own pre-epoch rate inside the window predicts >= 10 events (epoch >= 24h old; fades with the window)
# and in devstats.gha_logs: `event id collision` lines between two banded ids of different types or of the same
# type/repo with different time stamps mean GitHub changed its sequences again -> WARN (add a NativeIDBandRules row).
if run_section eventids; then
  section eventids "native event id bands: post-epoch raw ids / band-rule drift per project DB + banded collisions in gha_logs (epoch $EVENT_ID_BAND_EPOCH UTC, last ${EVENT_ID_DAYS}d)"
  for st in $STAGES; do
    collect_cj "$st"
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary PG pod - eventids skipped"; continue; }
    : > "$TMPD/eidlist-$st.txt"
    while IFS='|' read -r name sched susp lastsched lastok created; do
      case "$name" in
        devstats-affiliations-*|devstats-backups|devstats-affiliations) continue;;
        devstats-*) proj="${name#devstats-}";;
        *) continue;;
      esac
      db="$proj"
      [ "$proj" = "kubernetes" ] && db="gha"
      [ "$proj" = "all" ] && db="allprj"
      archived_db "$db" && continue
      echo "$db" >> "$TMPD/eidlist-$st.txt"
    done < "$TMPD/cjsched-$st.txt"
    ne="$(wc -l < "$TMPD/eidlist-$st.txt" | tr -d ' ')"
    ok "[$st] probing native event id bands in $ne project DBs (single in-pod pass)"
    {
      echo 'while read -r db; do'
      echo "  v=\$(psql -U $PG_USER -d \"\$db\" -tA -F'|' -c \"select count(*) filter (where id < 1000000000000 and created_at >= '$EVENT_ID_BAND_EPOCH'::timestamp), count(*) filter (where id >= 1000000000000 and ((type in ('PushEvent','CreateEvent','DeleteEvent')) <> (id / 1000000000000 = 2))), count(*) filter (where id >= 1000000000000 and created_at >= '$EVENT_ID_BAND_EPOCH'::timestamp), count(*) filter (where created_at < '$EVENT_ID_BAND_EPOCH'::timestamp) from gha_events where id > 0 and id < 281474976710656 and created_at >= now() - interval '$EVENT_ID_DAYS days' and (created_at >= '$EVENT_ID_BAND_EPOCH'::timestamp or id < 1000000000000)\" 2>/dev/null </dev/null)"
      echo '  echo "$db|${v:-err}"'
      echo 'done <<EOF_LIST'
      cat "$TMPD/eidlist-$st.txt"
      echo 'EOF_LIST'
    } > "$TMPD/eidscript-$st.sh"
    pg_script "$st" "$p" < "$TMPD/eidscript-$st.sh" > "$TMPD/eidout-$st.txt"
    # portable (GNU + BSD date) epoch parse via iso2epoch; an unparsable epoch is reported instead of failing open
    epoch_reached=0
    ep_epoch="$(iso2epoch "$(echo "$EVENT_ID_BAND_EPOCH" | sed 's/ /T/')Z")"
    if [ "$ep_epoch" = "0" ]; then warn "[$st] EVENT_ID_BAND_EPOCH '$EVENT_ID_BAND_EPOCH' is not parsable (expected 'YYYY-MM-DD HH:MM:SS' UTC)"
    elif [ "$NOW_EPOCH" -ge "$ep_epoch" ]; then epoch_reached=1; fi
    # "0 banded since the epoch" is a NOTE only when the DB's own pre-epoch rate (inside the window) predicts >= 10
    # events since the epoch and the epoch is >= 24h old; it fades out by itself once the window no longer spans the epoch
    age=$((NOW_EPOCH - ep_epoch)); pre=$((EVENT_ID_DAYS * 86400 - age)); quiet=0
    while IFS='|' read -r db rawc misc bandc prec; do
      [ -z "$db" ] && continue
      case "$rawc" in ''|err|*[!0-9]*) warn "[$st] $db: cannot probe gha_events native id bands"; continue;; esac
      [ "${rawc:-0}" -gt 0 ] && crit "[$st] $db: $rawc native event(s) created at/after the band epoch stored with a RAW id (< 10^12): an image without NativeIDBandRules still writes - fix the image, then UPDATE the rows (id + band*10^12) or delete the raw twins"
      [ "${misc:-0}" -gt 0 ] && crit "[$st] $db: $misc banded event(s) whose band disagrees with the type rule (Go/Rust NativeIDBandRules drift?)"
      if [ "${rawc:-0}" -eq 0 ] && [ "${misc:-0}" -eq 0 ]; then
        if [ "$epoch_reached" = "1" ] && [ "${bandc:-0}" -eq 0 ]; then
          if [ "$age" -ge 86400 ] && [ "$pre" -gt 0 ] && [ $((${prec:-0} * age)) -gt $((10 * pre)) ]; then note "[$st] $db: 0 events since the band epoch ($((age / 3600))h ago) although $prec native event(s) arrived in the $((pre / 3600))h before it (sync not running since the epoch?)"
          else quiet=$((quiet + 1)); fi
        else ok "[$st] $db: native id bands consistent ($bandc banded, 0 raw post-epoch, 0 mismatches)"; fi
      fi
    done < "$TMPD/eidout-$st.txt"
    [ "$quiet" -gt 0 ] && ok "[$st] $quiet project DB(s) have no events since the band epoch yet (nothing to verify there; 0 raw natives)"
    # banded-id collisions logged by the writer (devstats DB gha_logs) = GitHub changed its sequences again
    fc="$TMPD/eidcoll-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -tA -F'|' <<'SQL'"
      echo "with x as ("
      echo "  select proj, dt, msg,"
      echo "    substring(msg from 'collision: id ([0-9]+) ')::bigint as id,"
      echo "    substring(msg from 'already exists as \(([A-Za-z]+), ') as et,"
      echo "    substring(msg from 'already exists as \([A-Za-z]+, ([^,]+), ') as er,"
      echo "    substring(msg from 'already exists as \([A-Za-z]+, [^,]+, ([0-9-]{10} [0-9:]{8})') as ed,"
      echo "    substring(msg from 'new event \(([A-Za-z]+), ') as nt,"
      echo "    substring(msg from 'new event \([A-Za-z]+, ([^,]+), ') as nr,"
      echo "    substring(msg from 'new event \([A-Za-z]+, [^,]+, ([0-9-]{10} [0-9:]{8})') as nd"
      echo "  from gha_logs where msg like 'event id collision: id %' and dt > now() - interval '$EVENT_ID_DAYS days'"
      echo ")"
      echo "select 'all', count(*), count(distinct id), '' from x"
      echo "union all select 'banded_seq_change', count(*), count(distinct id), coalesce(max(proj || ' @ ' || to_char(dt, 'YYYY-MM-DD HH24:MI:SS') || ': ' || left(msg, 200)), '')"
      echo "  from x where id >= 1000000000000 and (et <> nt or (et = nt and er = nr and ed <> nd))"
      echo "union all select 'banded_renamed_repo', count(*), count(distinct id), '' from x where id >= 1000000000000 and et = nt and er <> nr;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$fc" || true
    while IFS='|' read -r k cntv dist smp; do
      case "$k" in
        all)                 ok "[$st] gha_logs: $cntv 'event id collision' line(s) ($dist distinct ids) in the last ${EVENT_ID_DAYS}d (pre-epoch/raw collisions are the known GitHub id reuse, skipped by the writer)";;
        banded_seq_change)   [ "${cntv:-0}" -gt 0 ] && warn "[$st] gha_logs: $cntv banded-id collision line(s) ($dist ids) between different types or the same event stamped differently: GitHub changed its event id sequences - add a NativeIDBandRules row (eventid.go + eventid.rs); sample: $smp" || ok "[$st] gha_logs: no banded-id collisions that would mean another GitHub sequence change";;
        banded_renamed_repo) [ "${cntv:-0}" -gt 0 ] && ok "[$st] gha_logs: $cntv banded-id collision line(s) ($dist ids) of the same event under a renamed repository (correct dedup)";;
      esac
    done < <(grep -E '^(all|banded_seq_change|banded_renamed_repo)\|' "$fc" || true)
    grep -q '^all|' "$fc" || warn "[$st] gha_logs: cannot scan for event id collisions"
  done
fi

# --------------------------------------------------------------------------------------------------- durations -----
# per-(proj, prog) run-duration statistics from gha_logs: every devstats tool logs all lines of one run with the
# same run_dt (= program start), so duration = max(dt) - run_dt per (proj, prog, run_dt) group. We compute
# min/avg/stddev/p95/max per (proj, prog) and flag anomalies three ways:
#   1. absolute per-prog thresholds (note/warn/crit) - judged per tool class:
#      - gha2db_sync/devstats are wrappers (full sync incl. child tools) - long is normal, only very long is bad
#      - ghapi2db/gha2db/get_repos are API/backfill-bound - hours are plausible for giant projects
#      - calc_metric runs once per metric - a single metric taking >30m is outstanding
#   2. own-history outlier: max > avg + 3*stddev (n>=8 runs, and max also >= max(10m, note-threshold/4) so that
#      statistically-significant-but-absolutely-tiny spikes of small projects don't spam the report)
#   3. fleet outlier: project's avg > DUR_FLEET_MULT x fleet median avg for the same prog (avg >= 10m)
# prog='api' is excluded (long-lived API server daemon, run_dt = server start, not a batch run).
# calc_metric additionally gets a per-(proj, metric SQL file) breakdown: each calc_metric run computes a single
# metric whose SQL file + period appear in its log lines ('Start(<type> € ./metrics/<dir>/<file>.sql €'
# '<from> € <to> € <period> € <flags>)'). Runs of one metric differ legitimately by period (d, d7, w, m, q, y,
# y10, annotation ranges a_*/c_* - y10 runs much longer than d7), so per (proj, SQL) only the longest-running
# period cohort is selected (highest max duration, then avg) and analyzed against the calc_metric absolute
# thresholds; outstanding items are reported individually as 'proj/calc_metric [sql @ period]', plus one
# summary line with analyzed/flagged pair counts.
if run_section durations; then
  section durations "per-project per-program run durations from gha_logs ($DBLOGS_DESC) - anomaly scan"
  for st in $STAGES; do
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary PG pod - durations skipped"; continue; }
    f="$TMPD/durations-$st.txt"
    {
      echo "psql -U $PG_USER -d devstats -qtA -F'|' <<'SQL'"
      echo "with runs as ("
      echo "  select proj, prog, run_dt, extract(epoch from max(dt) - run_dt) as dur, max(dt) as last_dt"
      echo "  from gha_logs"
      echo "  where proj <> '' and prog <> '' and prog <> 'api' and run_dt is not null and ${DBLOGS_PRED}"
      echo "  group by proj, prog, run_dt"
      echo "), stats as ("
      echo "  select proj, prog, count(*) as n,"
      echo "    min(dur)::bigint as mn, avg(dur)::bigint as av, coalesce(stddev(dur), 0)::bigint as sd,"
      echo "    percentile_cont(0.95) within group (order by dur)::bigint as p95, max(dur)::bigint as mx,"
      echo "    (array_agg(to_char(run_dt, 'MM-DD HH24:MI') order by dur desc))[1] as mx_start,"
      echo "    ((array_agg(run_dt order by run_dt desc))[1] = (array_agg(run_dt order by dur desc))[1]"
      echo "     and (array_agg(last_dt order by run_dt desc))[1] > now() - interval '20 minutes') as maybe_running"
      echo "  from runs group by proj, prog"
      echo "), mruns as ("
      echo "  select proj, run_dt, extract(epoch from max(dt) - run_dt) as dur, max(dt) as last_dt,"
      echo "    coalesce(max(substring(msg from 'metrics/[^ ,)]+[.]sql')), '?') as sqlf,"
      echo "    coalesce(max(split_part(msg, ' € ', 5)) filter (where (msg like 'Start(%' or msg like 'Time(%')"
      echo "      and msg like '%.sql%' and split_part(msg, ' € ', 5) <> ''), '?') as per"
      echo "  from gha_logs"
      echo "  where proj <> '' and prog = 'calc_metric' and run_dt is not null and ${DBLOGS_PRED}"
      echo "  group by proj, run_dt"
      echo "), msqlstats as ("
      echo "  select proj, sqlf, per, count(*) as n,"
      echo "    min(dur)::bigint as mn, avg(dur)::bigint as av, coalesce(stddev(dur), 0)::bigint as sd,"
      echo "    percentile_cont(0.95) within group (order by dur)::bigint as p95, max(dur)::bigint as mx,"
      echo "    (array_agg(to_char(run_dt, 'MM-DD HH24:MI') order by dur desc))[1] as mx_start,"
      echo "    ((array_agg(run_dt order by run_dt desc))[1] = (array_agg(run_dt order by dur desc))[1]"
      echo "     and (array_agg(last_dt order by run_dt desc))[1] > now() - interval '20 minutes') as maybe_running"
      echo "  from mruns group by proj, sqlf, per"
      echo "), msqlbest as ("
      echo "  select distinct on (proj, sqlf) *"
      echo "  from msqlstats order by proj, sqlf, mx desc, av desc"
      echo "), fleet as ("
      echo "  select prog, percentile_cont(0.5) within group (order by av)::bigint as med_av,"
      echo "    count(*) as nproj, max(mx)::bigint as fleet_mx"
      echo "  from stats group by prog"
      echo ")"
      echo "select 'dur', s.proj, s.prog, s.n, s.mn, s.av, s.sd, s.p95, s.mx, s.mx_start,"
      echo "  case when s.maybe_running then 'r' else '-' end, f.med_av,"
      echo "  case when s.n >= 8 and s.sd > 0 and s.mx > s.av + 3 * s.sd and s.mx >= 300 then 'h' else '-' end"
      echo "from stats s join fleet f using (prog)"
      echo "union all"
      echo "select 'fleet', prog, '', nproj, 0, med_av, 0, 0, fleet_mx, '', '', 0, ''"
      echo "from fleet"
      echo "union all"
      echo "select 'dsql', proj, sqlf, n, mn, av, sd, p95, mx, mx_start,"
      echo "  case when maybe_running then 'r' else '-' end, 0, per"
      echo "from msqlbest where mx >= 1800"  # only candidates cross the wire - keep in sync with cm_tn below
      echo "union all"
      echo "select 'dsqln', '', '', count(*), 0, 0, 0, 0, 0, '', '', 0, ''"
      echo "from msqlbest"
      echo "order by 1, 9 desc, 2, 3;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$f" || true
    if ! grep -q '^dur|' "$f"; then
      warn "[$st] durations: no per-run data extracted from gha_logs ($DBLOGS_DESC)"
      continue
    fi
    ndur=0
    while IFS='|' read -r tag proj prog n mn av sd p95 mx mxstart runningf medav histf; do
      [ "$tag" = "dur" ] || continue
      archived_db "$proj" && continue
      # guard against truncated/malformed rows (e.g. kubectl exec stream hiccup cutting a line short):
      # all numeric fields must be integers, else skip the row instead of tripping set -u / [ -ge ]
      if ! [[ "${n:-}" =~ ^-?[0-9]+$ && "${mn:-}" =~ ^-?[0-9]+$ && "${av:-}" =~ ^-?[0-9]+$ && "${sd:-}" =~ ^-?[0-9]+$ && "${p95:-}" =~ ^-?[0-9]+$ && "${mx:-}" =~ ^-?[0-9]+$ ]]; then
        warn "[$st] durations: skipped malformed stats row for '$proj/$prog' (truncated psql output?): n='${n:-}' mn='${mn:-}' av='${av:-}' sd='${sd:-}' p95='${p95:-}' mx='${mx:-}'"
        continue
      fi
      [[ "${medav:-}" =~ ^-?[0-9]+$ ]] || medav=0
      ndur=$((ndur+1))
      # absolute thresholds (seconds): note / warn / crit per tool class
      case "$prog" in
        gha2db_sync|devstats)          tn=21600; tw=43200; tc=64800;;   # wrappers: 6h/12h/18h
        ghapi2db)                      tn=10800; tw=21600; tc=43200;;   # API-bound: 3h/6h/12h
        gha2db)                        tn=7200;  tw=21600; tc=43200;;   # backfills: 2h/6h/12h
        get_repos)                     tn=7200;  tw=14400; tc=43200;;   # clones+orphans: 2h/4h/12h
        reconcile_dbs)                 tn=7200;  tw=14400; tc=43200;;   # allprj pulls from ~250 project DBs: 2h/4h/12h
        structure)                     tn=3600;  tw=10800; tc=21600;;   # 1h/3h/6h (allprj ~1.3h is known-heavy)
        calc_metric)                   tn=1800;  tw=5400;  tc=14400;;   # single metric: 30m/1.5h/4h
        import_affs|merge_dbs|sqlitedb) tn=21600; tw=86400; tc=172800;; # monthly/one-off giants: 6h/24h/48h
        *)                             tn=1800;  tw=7200;  tc=21600;;   # columns/tags/annotations/vars/...: 30m/2h/6h
      esac
      run_note=""
      [ "$runningf" = "r" ] && run_note=" (latest run may still be running)"
      det="$n run(s), min $(sfmt $mn), avg $(sfmt $av) ±$(sfmt $sd), p95 $(sfmt $p95), max $(sfmt $mx) (started $mxstart)$run_note"
      if [ "$mx" -ge "$tn" ] && { provisioning_db "$st" "$proj" || recently_provisioned_db "$st" "$proj"; }; then
        note "[$st] durations: $proj/$prog long run: $det - provisioning in progress/just finished (full-history run)"
      elif [ "$mx" -ge "$tc" ]; then
        crit "[$st] durations: $proj/$prog outstandingly long run: $det"
      elif [ "$mx" -ge "$tw" ]; then
        warn "[$st] durations: $proj/$prog very long run: $det"
      elif [ "$mx" -ge "$tn" ]; then
        note "[$st] durations: $proj/$prog long run: $det"
      elif [ "$histf" = "h" ] && [ "$mx" -ge $((tn / 4)) ] && [ "$mx" -ge 600 ]; then
        note "[$st] durations: $proj/$prog historical outlier (max >> avg+3σ): $det"
      elif [ "${medav:-0}" -gt 0 ] && [ "$av" -ge $((medav * DUR_FLEET_MULT)) ] && [ "$av" -ge 600 ]; then
        note "[$st] durations: $proj/$prog fleet outlier: avg $(sfmt $av) >= ${DUR_FLEET_MULT}x fleet median avg $(sfmt $medav) for $prog; $det"
      else
        ok "[$st] durations: $proj/$prog: $det"
      fi
    done < <(grep '^dur|' "$f")
    # calc_metric per-(proj, SQL) breakdown: per pair only the longest-running period cohort is shipped
    # (pre-filtered in SQL to mx >= cm_tn candidates + one 'dsqln' row carrying the analyzed-pairs count);
    # thresholds must stay in sync with the calc_metric entry in the per-prog case above
    cm_tn=1800; cm_tw=5400; cm_tc=14400
    ndsql="$(grep '^dsqln|' "$f" | head -n 1 | cut -d'|' -f4)"
    [[ "${ndsql:-}" =~ ^[0-9]+$ ]] || ndsql=0
    ndsqlflag=0
    while IFS='|' read -r tag proj sqlf n mn av sd p95 mx mxstart runningf _ per; do
      [ "$tag" = "dsql" ] || continue
      archived_db "$proj" && continue
      if ! [[ "${n:-}" =~ ^-?[0-9]+$ && "${mn:-}" =~ ^-?[0-9]+$ && "${av:-}" =~ ^-?[0-9]+$ && "${sd:-}" =~ ^-?[0-9]+$ && "${p95:-}" =~ ^-?[0-9]+$ && "${mx:-}" =~ ^-?[0-9]+$ ]]; then
        warn "[$st] durations: skipped malformed calc_metric per-SQL row for '$proj/${sqlf:-?}' (truncated psql output?): n='${n:-}' mn='${mn:-}' av='${av:-}' sd='${sd:-}' p95='${p95:-}' mx='${mx:-}'"
        continue
      fi
      [ "$mx" -ge "$cm_tn" ] || continue
      ndsqlflag=$((ndsqlflag+1))
      run_note=""
      [ "$runningf" = "r" ] && run_note=" (latest run may still be running)"
      det="$n run(s), min $(sfmt $mn), avg $(sfmt $av) ±$(sfmt $sd), p95 $(sfmt $p95), max $(sfmt $mx) (started $mxstart)$run_note"
      if [ "$mx" -ge "$cm_tc" ]; then
        crit "[$st] durations: $proj/calc_metric [${sqlf} @ ${per:-?}] outstandingly long run: $det"
      elif [ "$mx" -ge "$cm_tw" ]; then
        warn "[$st] durations: $proj/calc_metric [${sqlf} @ ${per:-?}] very long run: $det"
      else
        note "[$st] durations: $proj/calc_metric [${sqlf} @ ${per:-?}] long run: $det"
      fi
    done < <(grep '^dsql|' "$f")
    if [ "$ndsql" -gt 0 ]; then
      ok "[$st] durations: calc_metric per-SQL breakdown: analyzed $ndsql (proj, sql) pair(s) (longest period each), flagged $ndsqlflag"
    fi
    while IFS='|' read -r tag prog _ nproj _ medav _ _ fleetmx _; do
      [ "$tag" = "fleet" ] || continue
      ok "[$st] durations fleet: $prog over $nproj project(s): median avg $(sfmt $medav), fleet max $(sfmt $fleetmx)"
    done < <(grep '^fleet|' "$f")
    ok "[$st] durations: analyzed $ndur (proj, prog) pair(s) ($DBLOGS_DESC)"
  done
fi

# ----------------------------------------------------------------------------------------------------- patroni -----
if run_section patroni; then
  section patroni "patroni cluster, replication, slots, WAL, connections, long queries, vacuum blockers"
  for st in $STAGES; do
    p="${PRIMARY[$st]:-$(primary_pod "$st")}"
    [ -z "$p" ] && { crit "[$st] no primary pod"; continue; }
    kc "$st" exec -c "$PG_CONTAINER" "$p" -- patronictl list > "$TMPD/patroni-$st.txt" 2>/dev/null </dev/null
    if [ ! -s "$TMPD/patroni-$st.txt" ]; then
      crit "[$st] patronictl list returned nothing"
    else
      leaders="$(awk -F'|' '/\|/ && $4 ~ /Leader/ {c++} END{print c+0}' "$TMPD/patroni-$st.txt")"
      [ "$leaders" = "1" ] && ok "[$st] exactly one patroni Leader" || crit "[$st] patroni Leader count = $leaders"
      while IFS='|' read -r _ member host role state tl rlsn rlag alsn alag _; do
        member="$(echo "$member" | tr -d ' ')"; role="$(echo "$role" | tr -d ' ')"; state="$(echo "$state" | tr -d ' ')"
        [ -z "$member" ] && continue
        case "$state" in
          running|streaming) ok "[$st] member $member $role/$state";;
          *) crit "[$st] patroni member $member state=$state (role=$role)";;
        esac
        lagv="$(echo "${alag:-}" | tr -d ' ')"
        case "$lagv" in
          ''|Lag|*[!0-9]*) ;;
          *) [ "$lagv" -ge "$LAG_WARN_MB" ] && warn "[$st] member $member replay lag ${lagv}MB";;
        esac
      done < <(grep '^|' "$TMPD/patroni-$st.txt" | grep -v Member)
      tls="$(grep '^|' "$TMPD/patroni-$st.txt" | grep -v Member | awk -F'|' '{gsub(/ /,"",$6); if ($6 != "") print $6}' | sort -u | wc -l | tr -d ' ')"
      [ "$tls" = "1" ] && ok "[$st] single timeline across members" || warn "[$st] multiple patroni timelines: $tls"
    fi
    # PG internals (read-only, single in-pod pass) as $PG_SUPERUSER: $PG_USER, the fallback, has no right to read
    # replication details, the WAL directory or the sessions of other roles (no repl and wal rows, autovac always 0).
    # The long row counts client sessions only: seen by a superuser, the WAL senders are active since they connected.
    {
      echo "export PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60000 -c lock_timeout=5000 -c idle_session_timeout=60000'"
      echo "u='$PG_SUPERUSER'"
      echo "timeout 60 psql -X -U \"\$u\" -d postgres -tAc 'select 1' >/dev/null 2>&1 </dev/null || u='$PG_USER'"
      echo "timeout 120 psql -X -U \"\$u\" -d postgres -tA <<'SQL'"
      echo "select 'repl|'||coalesce(client_addr::text,'?')||'|'||state||'|'||coalesce(sync_state,'')||'|'||coalesce(pg_wal_lsn_diff(pg_current_wal_lsn(),replay_lsn)::bigint,0) from pg_stat_replication;"
      echo "select 'slot|'||slot_name||'|'||active::text||'|'||coalesce(pg_wal_lsn_diff(pg_current_wal_lsn(),restart_lsn)::bigint,0) from pg_replication_slots;"
      echo "select 'wal|'||count(*)||'|'||coalesce(sum(size),0)||'|'||(pg_size_bytes(current_setting('wal_keep_size'))+pg_size_bytes(current_setting('max_wal_size'))) from pg_ls_waldir() where name ~ '^[0-9A-F]{24}\$';"
      echo "select 'conn|'||count(*)||'|'||current_setting('max_connections') from pg_stat_activity;"
      echo "select 'long|'||count(*) from pg_stat_activity where backend_type='client backend' and state='active' and now()-query_start > interval '2 hours' and query not ilike 'autovacuum:%';"
      echo "select 'autovac|'||count(*) from pg_stat_activity where backend_type='autovacuum worker';"
      echo "select 'uptime|'||extract(epoch from now()-pg_postmaster_start_time())::bigint;"
      echo "SQL"
    } | pg_script "$st" "$p" > "$TMPD/pg-$st.txt"
    pg_wal_seen=0
    while IFS='|' read -r tag a b c d; do
      case "$tag" in
        repl)
          mb=$(( ${d:-0} / 1048576 ))
          if [ "$b" = "streaming" ]; then
            [ "$mb" -ge "$LAG_WARN_MB" ] && warn "[$st] replication to $a lag ${mb}MB" || ok "[$st] replication to $a streaming (lag ${mb}MB, ${c:-async})"
          else warn "[$st] replication to $a state=$b"; fi;;
        slot)
          mb=$(( ${c:-0} / 1048576 ))
          if [ "$b" = "t" ] || [ "$b" = "true" ]; then
            [ "$mb" -ge $((LAG_WARN_MB*4)) ] && warn "[$st] slot $a retains ${mb}MB WAL" || ok "[$st] slot $a active (retained ${mb}MB)"
          else warn "[$st] replication slot $a INACTIVE (retains ${mb}MB WAL)"; fi;;
        wal)  # segments | bytes | wal_keep_size + max_wal_size in bytes: what the server may keep by configuration
          [[ "${b:-}" =~ ^[0-9]+$ && "${c:-}" =~ ^[0-9]+$ ]] || continue
          pg_wal_seen=1
          gb=$(( b / 1073741824 )); wal_lim="$WAL_WARN_GB"; wal_why="WAL_WARN_GB"
          [[ "$wal_lim" =~ ^[0-9]+$ ]] || { wal_lim=$(( c / 1073741824 )); wal_why="wal_keep_size + max_wal_size"; }
          [ "$gb" -ge "$wal_lim" ] && warn "[$st] pg_wal: $a segments, ${gb}GB (>= ${wal_lim}GB, $wal_why)" || ok "[$st] pg_wal: $a segments, ${gb}GB (limit ${wal_lim}GB, $wal_why)";;
        conn)
          pct=$(( ${a:-0} * 100 / ${b:-1} ))
          [ "$pct" -ge "$CONN_WARN_PCT" ] && warn "[$st] connections $a/$b (${pct}%)" || ok "[$st] connections $a/$b (${pct}%)";;
        long)
          [ "${a:-0}" -gt 0 ] && note "[$st] $a active queries running > 2h" || ok "[$st] no queries > 2h";;
        autovac) ok "[$st] autovacuum workers: ${a:-0}";;
        uptime) ok "[$st] postgres uptime $(hfmt $(( ${a:-0} / 3600 )))";;
      esac
    done < "$TMPD/pg-$st.txt"
    [ "$pg_wal_seen" = "1" ] || note "[$st] pg_wal size not readable in pod $p as $PG_SUPERUSER or its fallback $PG_USER: replication lag, autovacuum workers and the queries of other roles may be missing too"
    # Vacuum blockers (read-only, second in-pod pass): what keeps autovacuum from freezing and cleaning up. A session
    # forgotten inside the database pod once did that to a whole stage for two months and no probe saw it. The pass
    # runs as $PG_SUPERUSER, which sees the sessions of every role ($PG_USER sees only its own; it is the fallback).
    # Temporary tables are looked up only in databases that have a session older than OLD_SESSION_DAYS: schema
    # pg_temp_N belongs to the backend pg_stat_get_backend_pid(N). Sessions on the local socket are those started
    # inside the pod, except postgres_fdw ones: the foreign tables of the shared affiliations database use that socket.
    {
      echo "export PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=60000 -c lock_timeout=5000 -c idle_session_timeout=60000'"
      echo "u='$PG_SUPERUSER'"
      echo "timeout 60 psql -X -U \"\$u\" -d postgres -tAc 'select 1' >/dev/null 2>&1 </dev/null || u='$PG_USER'"
      echo "timeout 120 psql -X -v ON_ERROR_STOP=1 -U \"\$u\" -d postgres -tA <<'SQL'"
      echo "select 'who|'||current_user||'|'||case when pg_has_role(current_user, 'pg_read_all_stats', 'USAGE') then 't' else 'f' end;"
      echo "select 'xid|'||current_setting('autovacuum_freeze_max_age')||'|'||max(age(datfrozenxid))||'|'||(select datname from pg_database order by age(datfrozenxid) desc, datname limit 1)||'|'||count(*) filter (where age(datfrozenxid) > current_setting('autovacuum_freeze_max_age')::bigint)||'|'||count(*) from pg_database;"
      echo "select 'xact|'||count(*) over ()||'|'||extract(epoch from now()-xact_start)::bigint||'|'||pid||'|'||coalesce(datname,'')||'|'||coalesce(usename,'')||'|'||left(translate(coalesce(application_name,''),'|','/'),40)||'|'||coalesce(state,'') from pg_stat_activity where backend_type='client backend' and pid<>pg_backend_pid() and xact_start < now() - interval '$XACT_WARN_HOURS hours' order by xact_start, pid limit 1;"
      echo "select 'local|'||count(*) over ()||'|'||extract(epoch from now()-backend_start)::bigint||'|'||pid||'|'||coalesce(datname,'')||'|'||coalesce(usename,'')||'|'||left(translate(coalesce(application_name,''),'|','/'),40)||'|'||coalesce(state,'')||'|'||coalesce(extract(epoch from now()-state_change)::bigint,0) from pg_stat_activity where backend_type='client backend' and pid<>pg_backend_pid() and client_addr is null and application_name is distinct from 'postgres_fdw' and backend_start < now() - interval '$OLD_SESSION_DAYS days' order by backend_start, pid limit 1;"
      echo "SQL"
      echo "echo \"rc|\$?\""
      echo "n=0; bad=0"
      echo "for db in \$(timeout 60 psql -X -U \"\$u\" -d postgres -tAc \"select distinct datname from pg_stat_activity where backend_type='client backend' and pid<>pg_backend_pid() and datname is not null and backend_start < now() - interval '$OLD_SESSION_DAYS days' order by 1 limit 50\" 2>/dev/null </dev/null); do"
      echo "  n=\$((n+1))"
      echo "  timeout 120 psql -X -v ON_ERROR_STOP=1 -U \"\$u\" -d \"\$db\" -tA <<'SQL' || bad=\$((bad+1))"
      echo "select 'temp|'||current_database()||'|'||a.pid||'|'||coalesce(a.usename,'')||'|'||left(translate(coalesce(a.application_name,''),'|','/'),40)||'|'||extract(epoch from now()-a.backend_start)::bigint||'|'||count(*)||'|'||coalesce(sum(pg_total_relation_size(c.oid)),0)||'|'||max(age(c.relfrozenxid))||'|'||case when a.backend_start < now() - interval '$TEMP_WARN_DAYS days' then 'w' else 'n' end"
      echo "from pg_class c join pg_namespace n on n.oid = c.relnamespace"
      echo "join pg_stat_activity a on a.pid = pg_stat_get_backend_pid(substring(n.nspname from '^pg_temp_([0-9]{1,9})\$')::int) and a.datname = current_database()"
      echo "where c.relkind = 'r' and c.relpersistence = 't' and a.backend_start < now() - interval '$OLD_SESSION_DAYS days'"
      echo "group by a.pid, a.usename, a.application_name, a.backend_start order by a.backend_start, a.pid;"
      echo "SQL"
      echo "done"
      echo "echo \"tempdone|\$n|\$bad\""
    } | pg_script "$st" "$p" > "$TMPD/pgvac-$st.txt"
    vb_who=""; vb_rc=""; vb_xid=0; vb_xact=0; vb_local=0; vb_temp=0; vb_dbs=""; vb_bad=0
    while IFS='|' read -r tag v1 v2 v3 v4 v5 v6 v7 v8 v9; do
      case "$tag" in
        who)
          vb_who="$v1"
          [ "$v2" = "t" ] || note "[$st] vacuum blockers probed as role $v1, which does not see the sessions of other roles (PG_SUPERUSER=$PG_SUPERUSER, pod $p)";;
        rc) vb_rc="$v1";;
        xid)  # limit | max age | its database | databases above the limit | databases
          [[ "${v1:-}" =~ ^[0-9]+$ && "${v2:-}" =~ ^[0-9]+$ && "$XID_AGE_MARGIN_M" =~ ^-?[0-9]+$ && "$XID_AGE_CRIT_M" =~ ^[0-9]+$ ]] || continue
          vb_xid=1
          if [ "$v2" -ge $((XID_AGE_CRIT_M * 1000000)) ]; then
            crit "[$st] transaction ID age $((v2 / 1000000))M in database $v3 ($v4 of $v5 databases above autovacuum_freeze_max_age $((v1 / 1000000))M): PostgreSQL refuses writes near 2147M - unblock vacuum now (old sessions, their temporary tables, long transactions)"
          elif [ "$v2" -ge $((v1 + XID_AGE_MARGIN_M * 1000000)) ]; then
            warn "[$st] transaction ID age $((v2 / 1000000))M in database $v3, $v4 of $v5 databases above autovacuum_freeze_max_age ($((v1 / 1000000))M): autovacuum is not freezing them - look for an old session, its temporary tables or a long transaction"
          else ok "[$st] transaction ID age: max $((v2 / 1000000))M ($v3), $v4 of $v5 databases above autovacuum_freeze_max_age ($((v1 / 1000000))M)"; fi;;
        xact)  # count | seconds of the oldest | pid | database | role | application | state
          [[ "${v2:-}" =~ ^[0-9]+$ ]] || continue
          vb_xact=1
          warn "[$st] $v1 transaction(s) open longer than ${XACT_WARN_HOURS}h (vacuum cannot clean up behind them): the oldest for $(dfmt "$v2"), pid $v3 (role $v5, application '$v6', database $v4, $v7)";;
        local)  # count | age of the oldest (seconds) | pid | database | role | application | state | seconds in that state
          [[ "${v2:-}" =~ ^[0-9]+$ && "${v8:-}" =~ ^[0-9]+$ ]] || continue
          vb_local=1
          note "[$st] $v1 session(s) started inside the database pod more than ${OLD_SESSION_DAYS}d ago (a forgotten 'kubectl exec ... psql'?): the oldest $(dfmt "$v2") ago, pid $v3 (role $v5, application '$v6', database $v4, $v7 for $(dfmt "$v8"))";;
        temp)  # database | pid | role | application | session age (seconds) | tables | bytes | max transaction ID age | w/n
          [[ "${v5:-}" =~ ^[0-9]+$ && "${v7:-}" =~ ^[0-9]+$ && "${v8:-}" =~ ^[0-9]+$ ]] || continue
          vb_temp=1
          vb_msg="[$st] session pid $v2 (role $v3, application '$v4', started $(dfmt "$v5") ago) owns $v6 temporary table(s) in database $v1 ($((v7 / 1048576))MB, transaction ID age $((v8 / 1000000))M): autovacuum cannot freeze them, so they hold back the transaction ID age of the database"
          if [ "$v9" = "w" ]; then warn "$vb_msg"; else note "$vb_msg"; fi;;
        tempdone) vb_dbs="$v1"; [[ "${v2:-}" =~ ^[0-9]+$ ]] && vb_bad="$v2";;
      esac
    done < "$TMPD/pgvac-$st.txt"
    if [ -z "$vb_who" ]; then
      note "[$st] vacuum blockers not probed: no answer from psql as $PG_SUPERUSER or $PG_USER in pod $p"
    elif [ "$vb_rc" != "0" ] || [ "$vb_xid" = "0" ] || [ -z "$vb_dbs" ] || [ "$vb_bad" != "0" ]; then
      [ "$vb_xid" = "1" ] && vb_msg="read" || vb_msg="not read"
      note "[$st] vacuum blockers only partly probed as role $vb_who: transaction ID age $vb_msg, session queries exit ${vb_rc:-unknown}, temporary tables unreadable in $vb_bad of ${vb_dbs:-unknown} database(s) with old sessions"
    else
      [ "$vb_xact" = "0" ] && ok "[$st] no transaction open longer than ${XACT_WARN_HOURS}h"
      [ "$vb_local" = "0" ] && ok "[$st] no session started inside the database pod more than ${OLD_SESSION_DAYS}d ago"
      [ "$vb_temp" = "0" ] && ok "[$st] no session older than ${OLD_SESSION_DAYS}d owns temporary tables ($vb_dbs database(s) with such sessions checked)"
    fi
  done
fi

# ----------------------------------------------------------------------------------------------------- storage -----
declare -A PV_BY_NODE=()
if run_section storage; then
  section storage "PV/PVC health, placements per node, capacities, openebs"
  kjson "$TMPD/pvs.json" get pv
  npv="$(jq '.items|length' "$TMPD/pvs.json")"
  ok "$npv PVs total"
  while IFS='|' read -r name phase; do
    [ -z "$name" ] && continue
    [ "$phase" = "Bound" ] || warn "PV $name phase=$phase"
  done < <(jq -r '.items[] | "\(.metadata.name)|\(.status.phase)"' "$TMPD/pvs.json")
  while read -r cnt node; do
    [ -z "${node:-}" ] && continue
    sz="$(jq -r --arg n "$node" '[.items[] | select((.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0] // "") == $n) | .spec.capacity.storage] | join(",")' "$TMPD/pvs.json" | head -c 200)"
    ok "node $node hosts $cnt local PVs"
    PV_BY_NODE[$node]="$cnt"
  done < <(jq -r '.items[] | .spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0] // empty' "$TMPD/pvs.json" | sort | uniq -c | awk '{print $1" "$2}')
  # openebs control plane
  oebs_bad="$(kubectl -n openebs get pods --no-headers 2>/dev/null | grep -cv ' Running ' || true)"
  if [ "${oebs_bad:-0}" -gt 0 ]; then warn "openebs namespace has $oebs_bad non-Running pods"; else ok "openebs control plane pods Running"; fi
fi

# ------------------------------------------------------------------------------------------------------ clones -----
if run_section clones; then
  section clones "git clones presence in every project repos PVC (batch ssh per node)"
  if [ ! -f projects.yaml ]; then
    warn "projects.yaml missing - cannot map projects to main repos; skipping"
  else
    # proj -> main_repo map (prod file; test-only projects picked from docker-images copy when present)
    awk '/^  [a-z0-9_-]+:$/{gsub(/[: ]/,""); p=$0} /^    main_repo: /{gsub(/'"'"'/,""); print p"|"$2}' projects.yaml > "$TMPD/mainrepos.txt"
    [ -f ../devstats-docker-images/devstats-helm/projects.yaml ] && \
      awk '/^  [a-z0-9_-]+:$/{gsub(/[: ]/,""); p=$0} /^    main_repo: /{gsub(/'"'"'/,""); print p"|"$2}' ../devstats-docker-images/devstats-helm/projects.yaml >> "$TMPD/mainrepos.txt"
    kjson "$TMPD/pvs.json" get pv
    for st in $STAGES; do
      kcj "$st" "$TMPD/pvc-$st.json" pvc
      : > "$TMPD/clonechk-$st.txt"   # node|path|proj|main_repo
      while IFS='|' read -r pvc vol; do
        case "$pvc" in devstats-pvc-*) proj="${pvc#devstats-pvc-}";; *) continue;; esac
        line="$(jq -r --arg v "$vol" '.items[] | select(.metadata.name==$v) | "\(.spec.local.path // .spec.hostPath.path // "")|\(.spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0] // "")"' "$TMPD/pvs.json")"
        path="${line%%|*}"; node="${line##*|}"
        [ -z "$path" ] || [ -z "$node" ] && { note "[$st] PVC $pvc: cannot resolve PV path/node"; continue; }
        mr="$(awk -F'|' -v p="$proj" '$1==p{print $2; exit}' "$TMPD/mainrepos.txt")"
        echo "$node|$path|$proj|${mr:-}" >> "$TMPD/clonechk-$st.txt"
      done < <(jq -r '.items[] | "\(.metadata.name)|\(.spec.volumeName)"' "$TMPD/pvc-$st.json")
      nch="$(wc -l < "$TMPD/clonechk-$st.txt" | tr -d ' ')"
      ok "[$st] checking clones on $nch project PVCs"
      for node in $NODES_LIST; do
        grep "^$node|" "$TMPD/clonechk-$st.txt" > "$TMPD/clonechk-$st-$node.txt" 2>/dev/null || continue
        [ -s "$TMPD/clonechk-$st-$node.txt" ] || continue
        {
          echo 'while IFS="|" read -r node path proj mr; do'
          echo '  d="$path/devstats_repos"'
          echo '  if [ ! -d "$d" ]; then echo "$proj|nodir"; continue; fi'
          echo '  n=$(find "$d" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | head -50 | wc -l)'
          echo '  if [ -n "$mr" ] && [ "$mr" != "" ]; then'
          echo '    if [ -d "$d/$mr/.git" ] || [ -f "$d/$mr/HEAD" ]; then echo "$proj|ok|$n"; else echo "$proj|nomain|$mr|$n"; fi'
          echo '  else'
          echo '    if [ "$n" -gt 0 ]; then echo "$proj|ok|$n"; else echo "$proj|empty"; fi'
          echo '  fi'
          echo 'done <<EOF_LIST'
          cat "$TMPD/clonechk-$st-$node.txt"
          echo 'EOF_LIST'
        } | ssh $SSH_OPTS "$SSH_USER@$node" bash -s > "$TMPD/cloneout-$st-$node.txt" 2>/dev/null
        while IFS='|' read -r proj status extra extra2; do
          if [ -n "$proj" ] && [ "$status" != "ok" ] && provisioning_db "$st" "$proj"; then note "[$st] $proj: clones not present yet ($status) in PVC on $node - provisioning in progress"; continue; fi
          case "$status" in
            ok) ok "[$st] $proj clones present on $node (${extra:-?} org dirs sampled)";;
            nomain) warn "[$st] $proj: main repo clone MISSING ($extra) in PVC on $node";;
            nodir) warn "[$st] $proj: devstats_repos dir missing in PVC on $node";;
            empty) warn "[$st] $proj: devstats_repos EMPTY on $node";;
            *) note "[$st] $proj: unparsable clone check result";;
          esac
        done < "$TMPD/cloneout-$st-$node.txt"
      done
    done
  fi
fi

# ----------------------------------------------------------------------------------------------------- nodesys -----
if run_section nodesys; then
  section nodesys "per-node: disks, inodes, memory, PSI, OOM, units, NTP, clock, bandwidth, btrfs, recompress"
  NODESYS_START="$(date +%s)"
  for node in $NODES_LIST; do
    (
      ssh $SSH_OPTS "$SSH_USER@$node" bash -s <<'REMOTE' > "$TMPD/node-$node.txt" 2>/dev/null
echo "reach|ok"
echo "epoch|$(date +%s)"
for m in / /data; do
  [ -d "$m" ] || continue
  df -P "$m" 2>/dev/null | awk -v m="$m" 'NR==2{gsub(/%/,"",$5); print "df|"m"|"$5"|"$2"|"$4}'
  df -Pi "$m" 2>/dev/null | awk -v m="$m" 'NR==2{gsub(/%/,"",$5); print "di|"m"|"$5}'
done
free -m 2>/dev/null | awk '/^Mem:/{printf "mem|%d|%d\n", $2, $3}'
for f in cpu memory io; do
  [ -f /proc/pressure/$f ] && awk -v f=$f '/^some/{gsub(/avg60=/,"",$3); print "psi|"f"|"$3}' /proc/pressure/$f
done
dmesg -T 2>/dev/null | grep -iE 'out of memory|oom-kill' | tail -2 | sed 's/^/oom|/'
echo "failed|$(systemctl --failed --no-legend 2>/dev/null | grep -c . || echo 0)"
echo "ntp|$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown)"
echo "load|$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
echo "cores|$(nproc 2>/dev/null || echo 0)"
IF=$(ip route show default 2>/dev/null | awk '{print $5; exit}')
if [ -n "$IF" ]; then
  R1=$(awk -v i="$IF:" '$1==i{print $2" "$10}' /proc/net/dev)
  sleep 2
  R2=$(awk -v i="$IF:" '$1==i{print $2" "$10}' /proc/net/dev)
  echo "net|$IF|$R1|$R2"
fi
if [ -d /data ] && command -v btrfs >/dev/null 2>&1; then
  btrfs device stats /data 2>/dev/null | awk '$2 != 0 {print "btrfserr|"$1"|"$2}'
  echo "btrfsok|checked"
fi
if [ -f /var/log/btrfs-recompress.log ]; then
  echo "recomp_mtime|$(stat -c %Y /var/log/btrfs-recompress.log 2>/dev/null || echo 0)"
  # inspect only the LAST v4 run block (from last '=== START' to EOF)
  if grep -q '^=== START' /var/log/btrfs-recompress.log 2>/dev/null; then
    # failure lines carry a time of day only ('... done rc=123 05:44:22'): stamp them with the block's
    # START date (the next day when the time is earlier than the START time) and pass the run start along;
    # rc=123 (xargs) whose only errors are 'cannot access ...: No such file or directory' = files that vanished
    # mid-run (PG temp relations) -> recomp_enoent (informational), a block without '=== END' -> recomp_noend
    awk 'BEGIN{n=0} /^=== START/{n=NR} {l[NR]=$0} END{for(i=n;i<=NR;i++) print l[i]}' /var/log/btrfs-recompress.log 2>/dev/null \
      | awk '
          NR==1 && $1=="===" && $2=="START" {sd=$3; st=$4; next}
          /^=== END/ {ended=1}
          /^ERROR: cannot access .*: No such file or directory$/ {enoent++; next}
          /^ERROR/ {other++}
          /rc=[1-9]/ {
            line=$0
            if (sd!="" && match(line, /[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/)) {
              t=substr(line, RSTART); d=sd
              if (t < st) { cmd="date -u -d \"" sd " +1 day\" +%F"; cmd | getline d; close(cmd) }
              line=substr(line, 1, RSTART-1) d " " t " UTC"
            }
            bad[++nb]=line
          }
          END {
            s=(sd!="" ? "run started " sd " " st " UTC" : "run start unknown")
            for (i=(nb>2?nb-1:1); i<=nb; i++)
              print ((other==0 && enoent>0 && bad[i] ~ /rc=123/) ? "recomp_enoent|" s "|" bad[i] "|" enoent : "recomp_bad|" s "|" bad[i])
            if (!ended && sd!="") print "recomp_noend|" s
          }'
    echo "recomp_v4|yes"
  else
    echo "recomp_v4|no"
  fi
fi
[ -f /etc/cron.d/btrfs-recompress ] && echo "recomp_cron|present" || echo "recomp_cron|missing"
REMOTE
    ) &
  done
  wait
  for node in $NODES_LIST; do
    f="$TMPD/node-$node.txt"
    if ! grep -q '^reach|ok' "$f" 2>/dev/null; then crit "node $node UNREACHABLE via ssh"; continue; fi
    ok "node $node ssh reachable"
    while IFS='|' read -r tag a b c d; do
      case "$tag" in
        epoch)
          # node-vs-local clock offset is informational only (local host clock may drift) - VERBOSE/DEBUG only
          _now="$(date +%s)"
          if [ "$a" -lt $(( NODESYS_START - SKEW_WARN )) ] || [ "$a" -gt $(( _now + SKEW_WARN )) ]; then
            ok "node $node clock offset vs local host (node epoch $a vs local window $NODESYS_START..$_now)"
          else
            ok "node $node clock in sync"
          fi;;
        df)
          if [ "$b" -ge "$DF_CRIT" ]; then crit "node $node $a disk ${b}% used"
          elif [ "$b" -ge "$DF_WARN" ]; then warn "node $node $a disk ${b}% used"
          else ok "node $node $a disk ${b}% used"; fi;;
        di)
          [ "$b" -ge "$INODE_WARN" ] 2>/dev/null && warn "node $node $a inodes ${b}% used" || ok "node $node $a inodes ${b}%";;
        mem)
          pct=$(( ${b:-0} * 100 / ( ${a:-1} == 0 ? 1 : a ) ))
          [ "$pct" -ge "$MEM_WARN" ] && warn "node $node memory ${pct}% used (${b}/${a} MB)" || ok "node $node memory ${pct}% (${b}/${a} MB)";;
        psi)
          v="${b%%.*}"
          case "$a" in
            cpu) t=$PSI_CPU_WARN;; memory) t=$PSI_MEM_WARN;; io) t=$PSI_IO_WARN;; *) t=100;;
          esac
          [ "${v:-0}" -ge "$t" ] 2>/dev/null && warn "node $node PSI $a some/avg60=${b}" || ok "node $node PSI $a avg60=${b}";;
        oom) note "node $node OOM event in dmesg: $(echo "$a|$b|$c" | head -c 160)";;
        failed) [ "${a:-0}" -gt 0 ] && warn "node $node has $a failed systemd units" || ok "node $node no failed units";;
        ntp) [ "$a" = "yes" ] && ok "node $node NTP synchronized" || warn "node $node NTP not synchronized ($a)";;
        load) ok "node $node loadavg $a $b $c";;
        net)
          r1rx="$(echo "$b" | awk '{print $1}')"; r1tx="$(echo "$b" | awk '{print $2}')"
          r2rx="$(echo "$c" | awk '{print $1}')"; r2tx="$(echo "$c" | awk '{print $2}')"
          rx=$(( (r2rx - r1rx) / 2 / 1048576 )); tx=$(( (r2tx - r1tx) / 2 / 1048576 ))
          ok "node $node net($a) rx ${rx}MB/s tx ${tx}MB/s (2s sample)";;
        btrfserr) warn "node $node btrfs device error counter: $a = $b";;
        btrfsok) ok "node $node btrfs device error counters all zero";;
        recomp_mtime)
          agd=$(( (NOW_EPOCH - ${a:-0}) / 86400 ))
          [ "$agd" -gt "$RECOMPRESS_MAX_DAYS" ] && warn "node $node btrfs-recompress last activity ${agd}d ago (> ${RECOMPRESS_MAX_DAYS}d)" || ok "node $node btrfs-recompress log active ${agd}d ago";;
        recomp_bad) warn "node $node btrfs-recompress last run failure ($a): $(echo "$b${c:+|$c}${d:+|$d}" | head -c 160)";;
        recomp_enoent) note "node $node btrfs-recompress last run ($a) ended rc=123 only because $c file(s) vanished mid-run (PG temp relations; tolerated by the hardened script): $(echo "$b" | head -c 120)";;
        recomp_noend) note "node $node btrfs-recompress last run ($a) has no '=== END' line (aborted/killed?)";;
        recomp_v4) [ "$a" = "yes" ] && ok "node $node recompress log has v4 run blocks" || note "node $node recompress: no v4 run yet (scheduled monthly; old-format log only)";;
        recomp_cron) [ "$a" = "present" ] && ok "node $node recompress cron present" || warn "node $node /etc/cron.d/btrfs-recompress MISSING";;
      esac
    done < "$f"
  done
fi

# --------------------------------------------------------------------------------------------------------- web -----
HOSTS_FILE="$TMPD/hosts.txt"
collect_hosts() {
  [ -s "$HOSTS_FILE" ] && return
  for st in $STAGES; do
    kca "$st" get ingress -A -o json 2>/dev/null | jq -r '.items[] | select(.metadata.name | startswith("cm-acme") | not) | .spec.rules[].host // empty | select(. != "" and . != "null")'
  done | sort -u > "$HOSTS_FILE"
}
if run_section web; then
  section web "HTTPS liveness of every ingress host (grafanas, statics, API, backups page)"
  collect_hosts
  nh="$(wc -l < "$HOSTS_FILE" | tr -d ' ')"
  ok "checking $nh hostnames (${PAR}x parallel, timeout ${HTTP_TIMEOUT}s)"
  xargs -n1 -P "$PAR" -I{} sh -c '
    out=$(curl -sk -o /dev/null -w "%{http_code}|%{time_total}" --max-time '"$HTTP_TIMEOUT"' "https://{}/" 2>/dev/null)
    echo "{}|$out"
  ' < "$HOSTS_FILE" > "$TMPD/webout.txt" 2>/dev/null
  # serial confirm pass for failures (parallel burst can rate-limit/starve conns -> false 000s)
  grep '|000|' "$TMPD/webout.txt" | cut -d'|' -f1 > "$TMPD/webfail.txt" || true
  if [ -s "$TMPD/webfail.txt" ]; then
    while read -r h; do
      sleep 1
      out=$(curl -sk -o /dev/null -w "%{http_code}|%{time_total}" --max-time "$HTTP_TIMEOUT" "https://$h/" 2>/dev/null)
      sed -i.bak "s#^$h|000|.*#$h|$out#" "$TMPD/webout.txt" 2>/dev/null || true
    done < "$TMPD/webfail.txt"
  fi
  while IFS='|' read -r h code t; do
    ts="${t%%.*}"
    case "$code" in
      200|301|302|303|307|308|401) 
        [ "${ts:-0}" -ge 10 ] && note "https://$h slow: ${t}s (HTTP $code)" || ok "https://$h HTTP $code (${t}s)";;
      000) if archived_host "$h"; then ok "https://$h unreachable (archived project - no instance expected)"; elif known_down "$h"; then note "https://$h unreachable (KNOWN_DOWN_HOSTS_RE match)"; else crit "https://$h UNREACHABLE (timeout/conn failure)"; fi;;
      *) if archived_host "$h"; then ok "https://$h HTTP $code (archived project - no instance expected)"; elif known_down "$h"; then note "https://$h HTTP $code (KNOWN_DOWN_HOSTS_RE match)"; else warn "https://$h HTTP $code"; fi;;
    esac
  done < "$TMPD/webout.txt"
  # grafana deployments health per stage
  for st in $STAGES; do
    while IFS='|' read -r name des avail; do
      [ -z "$name" ] && continue
      [ "${avail:-0}" -lt "${des:-1}" ] && warn "[$st] deployment $name available $avail/$des" 
    done < <(kc "$st" get deploy -o json 2>/dev/null | jq -r '.items[] | "\(.metadata.name)|\(.spec.replicas)|\(.status.availableReplicas // 0)"')
    ndep="$(kc "$st" get deploy --no-headers 2>/dev/null | wc -l | tr -d ' ')"
    ok "[$st] $ndep deployments checked for availability"
  done
  # DevStats API deep check
  api_out="$(curl -sk --max-time "$HTTP_TIMEOUT" -XPOST -H 'Content-Type: application/json' -d '{"api":"Health","payload":{"project":"all"}}' https://devstats.cncf.io/api/v1 2>/dev/null)"
  if grep -q '"events":[0-9]' <<<"$api_out"; then ok "DevStats API Health: $api_out"; else warn "DevStats API Health endpoint bad response: $(echo "$api_out" | head -c 160)"; fi
fi

# ----------------------------------------------------------------------------------------------------- backups -----
if run_section backups; then
  section backups "backups CJ, nginx backups page presence + per-DB dump freshness"
  collect_cj prod
  BK_LASTOK_EPOCH=0
  line="$(grep '^devstats-backups|' "$TMPD/cjsched-prod.txt" || true)"
  if [ -n "$line" ]; then
    lastok="$(echo "$line" | cut -d'|' -f5)"
    created="$(echo "$line" | cut -d'|' -f6)"
    if [ -n "$lastok" ]; then
      BK_LASTOK_EPOCH="$(iso2epoch "$lastok")"
      a=$(age_h "$(iso2epoch "$lastok")")
      [ "$a" -gt $((BACKUP_WARN_DAYS*24)) ] && warn "backups CJ last success $(hfmt $a) ago" || ok "backups CJ last success $(hfmt $a) ago (schedule $(echo "$line" | cut -d'|' -f2))"
    elif [ "$(age_h "$(iso2epoch "$created")")" -gt $((BACKUP_WARN_DAYS*24)) ]; then
      warn "backups CJ never succeeded although $(hfmt $(age_h "$(iso2epoch "$created")")) old"
    else
      ok "backups CJ not due yet (young CJ; page freshness checked below)"
    fi
  else
    warn "devstats-backups CronJob not found"
  fi
  page="$(curl -sk --max-time 30 "https://devstats.cncf.io/backups/" 2>/dev/null)"
  # transient-guard: up to 3 retries with backoff (ingress may be busy right after web section burst)
  for _try in 1 2 3; do
    grep -q 'Index of /backups/' <<<"$page" && break
    sleep $((_try*5)); page="$(curl -sk --max-time 30 "https://devstats.cncf.io/backups/" 2>/dev/null)"
  done
  if ! grep -q 'Index of /backups/' <<<"$page"; then
    crit "backups page https://devstats.cncf.io/backups/ not serving an index"
  else
    ok "backups page serving nginx index"
    # normalize: one <a ...> entry per line (page may be served as a single line)
    echo "$page" | sed 's/<a /\
<a /g' | awk -F'"' '/^<a href=".*\.(dump|tar\.xz)"/{split($0,a,"</a>"); n=$2; rest=a[2]; gsub(/^ +/,"",rest); split(rest,b," "); print n"|"b[1]" "b[2]"|"b[3]}' > "$TMPD/backups.txt"
    ndumps="$(wc -l < "$TMPD/backups.txt" | tr -d ' ')"
    [ "$ndumps" = "0" ] && crit "backups page lists no dump/tar.xz files" || ok "backups page lists $ndumps backup files"
    stale=0
    : > "$TMPD/proddbs.txt"
    [ -f devel/all_prod_dbs.txt ] && tr ' \t' '\n' < devel/all_prod_dbs.txt | sed '/^$/d' > "$TMPD/proddbs.txt"
    while IFS='|' read -r fn dt sz; do
      ep="$(ngx2epoch "$dt")"
      [ "$ep" = "0" ] && { note "backup $fn: unparsable date '$dt'"; continue; }
      ad=$(( (NOW_EPOCH - ep) / 86400 ))
      if [ "$ad" -gt "$BACKUP_WARN_DAYS" ]; then
        if [ -s "$TMPD/proddbs.txt" ] && ! grep -qx "${fn%%.*}" "$TMPD/proddbs.txt"; then note "orphaned backup $fn (no such DB in devel/all_prod_dbs.txt) is ${ad}d old"
        else stale=$((stale+1)); warn "backup $fn is ${ad}d old (> ${BACKUP_WARN_DAYS}d)"; fi
      else ok "backup $fn ${ad}d old ($sz bytes)"; fi
    done < "$TMPD/backups.txt"
    # DBs missing a dump entirely (a DB provisioned after the last backups run is only covered by the next run -> NOTE)
    if [ -f devel/all_prod_dbs.txt ]; then
      miss=0
      while read -r db; do
        [ -z "$db" ] && continue
        case "$db" in devstats) continue;; esac
        archived_db "$db" && { note "archived project DB $db skipped in backups check"; continue; }
        grep -qE "^$db\.(dump|tar\.xz)\|" "$TMPD/backups.txt" && continue
        if provisioning_db prod "$db" || recently_provisioned_db prod "$db"; then
          note "no backup yet for DB $db (provisioning in progress/just finished; the next backups CJ run covers it)"; continue
        fi
        pinfo="$(printf 'psql -U %s -d %s -tAc "select extract(epoch from max(dt))::bigint || %s || to_char(max(dt), %s) from gha_computed where metric = %s"\n' "$PG_USER" "$db" "'|'" "'YYYY-MM-DD HH24:MI'" "'provisioned'" | pg_script prod "${PRIMARY[prod]:-$(primary_pod prod)}" | tr -d '\n')"
        pep="${pinfo%%|*}"; case "$pep" in ''|*[!0-9]*) pep=0;; esac
        if [ "$pep" -gt "$BK_LASTOK_EPOCH" ] && [ "$pep" -gt 0 ]; then
          note "no backup yet for DB $db ('provisioned' set ${pinfo#*|} UTC, after the last backups run; covered by the next run)"
        else
          miss=$((miss+1)); warn "no backup (dump/tar.xz) found for DB $db"
        fi
      done < <(tr ' \t' '\n' < devel/all_prod_dbs.txt | sed '/^$/d')
      [ "$miss" = "0" ] && ok "every DB from devel/all_prod_dbs.txt has a backup on the backups page"
    fi
    grep -q 'href="grafana' <<<"$page" && ok "grafana/ backups subdir present" || warn "grafana/ backups subdir missing on backups page"
  fi
fi

# ------------------------------------------------------------------------------------------------------- certs -----
if run_section certs; then
  section certs "TLS secret expiries, live endpoint certs, stuck ACME challenges"
  kjson "$TMPD/tls.json" get secret -A --field-selector type=kubernetes.io/tls
  nsec="$(jq '.items|length' "$TMPD/tls.json")"
  ok "$nsec TLS secrets found"
  while IFS='|' read -r ns name crt; do
    [ -z "$crt" ] && continue
    end="$(echo "$crt" | openssl base64 -d -A 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
    if [ -z "$end" ]; then
      warn "tls secret $ns/$name: cannot parse certificate (truncated kubectl snapshot?)"
      continue
    fi
    # single decode + epoch math (repeated decode pipelines proved flaky under WAN hiccups)
    end_epoch="$(iso2epoch "$end")"
    if [ "$end_epoch" -le 0 ]; then
      warn "tls secret $ns/$name: cannot parse expiry date '$end'"
    elif [ "$end_epoch" -le $((NOW_EPOCH + CERT_CRIT_DAYS*86400)) ]; then
      crit "tls secret $ns/$name expires within ${CERT_CRIT_DAYS}d: $end"
    elif [ "$end_epoch" -le $((NOW_EPOCH + CERT_WARN_DAYS*86400)) ]; then
      warn "tls secret $ns/$name expires within ${CERT_WARN_DAYS}d: $end"
    else
      ok "tls secret $ns/$name valid past ${CERT_WARN_DAYS}d (until $end)"
    fi
  done < <(jq -r '.items[] | "\(.metadata.namespace)|\(.metadata.name)|\(.data["tls.crt"] // "")"' "$TMPD/tls.json")
  # live endpoint certs for apex hosts
  for h in devstats.cncf.io teststats.cncf.io devstats.cd.foundation devstats.graphql.org; do
    end="$(echo | openssl s_client -servername "$h" -connect "$h:443" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)"
    if [ -z "$end" ]; then warn "cannot read live TLS cert of $h"; continue; fi
    if echo | openssl s_client -servername "$h" -connect "$h:443" 2>/dev/null | openssl x509 -noout -checkend $((CERT_WARN_DAYS*86400)) >/dev/null 2>&1; then
      ok "live cert $h valid past ${CERT_WARN_DAYS}d ($end)"
    else
      warn "live cert $h expires within ${CERT_WARN_DAYS}d: $end"
    fi
  done
  # stuck ACME solver ingresses (should exist only minutes during renewal)
  while IFS='|' read -r ns name created host; do
    [ -z "$name" ] && continue
    a=$(age_h "$(iso2epoch "$created")")
    if [ "$a" -ge 2 ]; then
      if archived_host "$host"; then ok "stuck ACME challenge for archived-project host $host ($(hfmt $a) old)"; elif known_down "$host"; then note "stuck ACME challenge for host $host ($(hfmt $a) old, KNOWN_DOWN_HOSTS_RE match)"; else warn "stuck ACME challenge: ingress $ns/$name for $host ($(hfmt $a) old) - cert order not completing"; fi
    else
      note "active ACME challenge for $host"
    fi
  done < <(kubectl get ingress -A -o json | jq -r '.items[] | select(.metadata.name | startswith("cm-acme")) | "\(.metadata.namespace)|\(.metadata.name)|\(.metadata.creationTimestamp)|\(.spec.rules[0].host)"')
  # cert-manager pods
  cmbad="$(kubectl -n cert-manager get pods --no-headers 2>/dev/null | grep -cv ' Running ' || true)"
  [ "${cmbad:-0}" -gt 0 ] && warn "cert-manager has $cmbad non-Running pods" || ok "cert-manager pods Running"
fi

# --------------------------------------------------------------------------------------------------------- dns -----
if run_section dns; then
  section dns "resolution of every ingress host + per-domain-family IP invariants"
  collect_hosts
  # family apex IPs
  declare -A APEX=()
  for fam in devstats.cncf.io teststats.cncf.io devstats.cd.foundation devstats.graphql.org; do
    ip="$(resolve_a "$fam")"
    if [ -n "$ip" ]; then APEX[$fam]="$ip"; ok "apex $fam -> $ip"; elif known_down "$fam"; then note "apex $fam does not resolve (KNOWN_DOWN_HOSTS_RE match)"; else crit "apex $fam does not resolve"; fi
  done
  export -f resolve_a
  xargs -n1 -P "$PAR" -I{} bash -c 'echo "{}|$(resolve_a "{}")"' < "$HOSTS_FILE" > "$TMPD/dnsout.txt" 2>/dev/null
  while IFS='|' read -r h ip; do
    if [ -z "$ip" ]; then if archived_host "$h"; then ok "host $h does not resolve (archived project)"; elif known_down "$h"; then note "host $h does not resolve (KNOWN_DOWN_HOSTS_RE match)"; else crit "host $h does NOT resolve"; fi; continue; fi
    fam=""
    case "$h" in
      *teststats.cncf.io) fam=teststats.cncf.io;;
      *devstats.cncf.io|devstats.cncf.io) fam=devstats.cncf.io;;
      *devstats.cd.foundation) fam=devstats.cd.foundation;;
      *devstats.graphql.org) fam=devstats.graphql.org;;
    esac
    if [ -n "$fam" ] && [ -n "${APEX[$fam]:-}" ]; then
      if [ "$ip" = "${APEX[$fam]}" ]; then ok "$h -> $ip (matches $fam)"; else warn "$h -> $ip differs from $fam apex ${APEX[$fam]}"; fi
    else
      ok "$h -> $ip"
    fi
  done < "$TMPD/dnsout.txt"
fi

# ----------------------------------------------------------------------------------------------------- traffic -----
# Ingress traffic assessment from ingress-nginx controller access logs (READ ONLY - kubectl logs).
# Reports overall / bots / non-bots classes separately (TRAFFIC_CLASSES): request counts, avg rps, status mix,
# latency percentiles, top agents/projects/IPs. Info is printed plainly; NOTE for anomalies; WARN only when the
# traffic level is genuinely disturbing to the cluster (sustained high rps, high 5xx share, heavy bot pressure).
if run_section traffic; then
  section traffic "ingress traffic overall/bots/non-bots (last ${TRAFFIC_WINDOW_MIN}m of controller access logs)"
  TRAFFIC_WINDOW_S=$((TRAFFIC_WINDOW_MIN*60))
  for st in $STAGES; do
    ns="devstats-$st"
    pods="$(kubectl --context "$st" -n "$ns" get pods --no-headers -o custom-columns=:metadata.name 2>/dev/null | grep -E 'ingress-nginx-controller' || true)"
    if [ -z "$pods" ]; then warn "[$st] no ingress-nginx controller pods found in $ns"; continue; fi
    raw="$TMPD/traffic-$st.raw"; : > "$raw"
    for p in $pods; do
      kubectl --context "$st" -n "$ns" logs "$p" --since="${TRAFFIC_WINDOW_MIN}m" >> "$raw" 2>/dev/null || true
    done
    acc="$TMPD/traffic-$st.acc"
    grep -E '^[0-9a-fA-F.:]+ - ' "$raw" > "$acc" || true
    total="$(wc -l < "$acc" | tr -d '[:space:]')"
    # controller warning/error lines (klog W.../E... prefixes) - not requests, but cheap cluster-health signal
    ctlerr="$(grep -cE '^[WE][0-9]{4}' "$raw" || true)"
    if [ "$total" -eq 0 ]; then
      note "[$st] no access-log lines in the last ${TRAFFIC_WINDOW_MIN}m (no traffic or logging disabled)"
      continue
    fi
    # one awk pass -> class<TAB>statusclass<TAB>reqtime<TAB>agent<TAB>project<TAB>ip records (overall + bots|nonbots)
    per="$TMPD/traffic-$st.per"
    awk -F'"' -v botre="$TRAFFIC_BOT_RE" -v stg="$st" '
      NF < 7 { next }
      {
        ip = $1; sub(/ .*/, "", ip)
        n = split($3, s3, " "); status = (n >= 1 ? s3[1] : "0")
        sc = substr(status, 1, 1) "xx"
        n = split($7, s7, " "); rt = (n >= 2 ? s7[2] : "0")
        proj = (n >= 3 ? s7[3] : "[]"); gsub(/[][]/, "", proj)
        sub("^devstats-" stg "-", "", proj); sub(/^devstats-service-/, "", proj)
        sub(/^devstats-/, "", proj); sub(/-[0-9]+$/, "", proj)
        if (proj == "") proj = "(unrouted)"
        ua = tolower($6)
        if (ua == "-" || ua == "" || ua ~ botre) {
          cls = "bots"
          if (match(ua, botre)) agent = substr(ua, RSTART, RLENGTH); else agent = "(empty-ua)"
        } else {
          cls = "nonbots"
          if (ua ~ /firefox/) agent = "firefox"; else if (ua ~ /edg/) agent = "edge"
          else if (ua ~ /chrome/) agent = "chrome"; else if (ua ~ /safari/) agent = "safari"
          else { agent = $6; sub(/ .*/, "", agent); sub(/\/.*/, "", agent); agent = tolower(agent) }
        }
        print "overall\t" sc "\t" rt "\t" agent "\t" proj "\t" ip
        print cls "\t" sc "\t" rt "\t" agent "\t" proj "\t" ip
      }' "$acc" > "$per"
    # per-class aggregates
    declare -A T_CNT=()
    for cls in overall bots nonbots; do
      stats="$(awk -F'\t' -v c="$cls" -v w="$TRAFFIC_WINDOW_S" '
        $1 != c { next }
        { n++; sc[$2]++ }
        END {
          if (!n) { print "0 0 0 0 0 0 0"; exit }
          printf "%d %.2f %.1f %.1f %.1f %.1f\n", n, n/w, 100*sc["2xx"]/n, 100*sc["3xx"]/n, 100*sc["4xx"]/n, 100*sc["5xx"]/n
        }' "$per")"
      read -r cnt rps p2 p3 p4 p5 <<<"$stats"
      T_CNT[$cls]="$cnt"
      case " $TRAFFIC_CLASSES " in *" $cls "*) ;; *) continue;; esac
      if [ "$cnt" -eq 0 ]; then echo "  [$st] $cls: 0 requests"; continue; fi
      # latency percentiles for this class
      lat="$(awk -F'\t' -v c="$cls" '$1==c{print $3}' "$per" | sort -n | awk '
        { v[NR] = $1 }
        END { if (NR) printf "%.2f/%.2f/%.2f", v[int(NR*0.50)+ (NR*0.50==int(NR*0.50)?0:1)], v[int(NR*0.95)+(NR*0.95==int(NR*0.95)?0:1)], v[NR] }')"
      share=""
      if [ "$cls" != "overall" ] && [ "${T_CNT[overall]}" -gt 0 ]; then
        share=", $(awk -v a="$cnt" -v b="${T_CNT[overall]}" 'BEGIN{printf "%.1f", 100*a/b}')% of traffic"
      fi
      echo "  [$st] $cls: $cnt req (avg $rps rps$share), status 2xx ${p2}% 3xx ${p3}% 4xx ${p4}% 5xx ${p5}%, lat p50/p95/max ${lat}s"
      topa="$(awk -F'\t' -v c="$cls" '$1==c{print $4}' "$per" | sort | uniq -c | sort -rn | head -3 | awk '{printf "%s%s %d", (NR>1?", ":""), $2, $1}')"
      topp="$(awk -F'\t' -v c="$cls" '$1==c{print $5}' "$per" | sort | uniq -c | sort -rn | head -3 | awk '{printf "%s%s %d", (NR>1?", ":""), $2, $1}')"
      echo "  [$st] $cls top agents: $topa; top projects: $topp"
      ok "[$st] traffic class $cls assessed ($cnt requests)"
      # class thresholds
      p95="$(cut -d/ -f2 <<<"$lat")"
      if [ "$cls" = "overall" ]; then
        if awk -v a="$rps" -v b="$TRAFFIC_RPS_WARN" 'BEGIN{exit !(a>=b)}'; then
          warn "[$st] overall traffic $rps rps sustained over ${TRAFFIC_WINDOW_MIN}m (>= $TRAFFIC_RPS_WARN) - disturbing to cluster"
        elif awk -v a="$rps" -v b="$TRAFFIC_RPS_NOTE" 'BEGIN{exit !(a>=b)}'; then
          note "[$st] overall traffic elevated: $rps rps (>= $TRAFFIC_RPS_NOTE)"
        fi
        if [ "$cnt" -ge 200 ]; then
          if awk -v a="$p5" -v b="$TRAFFIC_5XX_WARN" 'BEGIN{exit !(a>=b)}'; then
            warn "[$st] 5xx responses ${p5}% of $cnt requests (>= ${TRAFFIC_5XX_WARN}%) - backends distressed"
          elif awk -v a="$p5" -v b="$TRAFFIC_5XX_NOTE" 'BEGIN{exit !(a>=b)}'; then
            note "[$st] 5xx responses ${p5}% of $cnt requests (>= ${TRAFFIC_5XX_NOTE}%)"
          fi
        fi
        awk -v a="$p95" -v b="$TRAFFIC_P95_NOTE" 'BEGIN{exit !(a>=b)}' \
          && note "[$st] p95 request latency ${p95}s (>= ${TRAFFIC_P95_NOTE}s)"
      elif [ "$cls" = "bots" ]; then
        if awk -v a="$rps" -v b="$TRAFFIC_BOT_RPS_WARN" 'BEGIN{exit !(a>=b)}'; then
          warn "[$st] bot traffic alone $rps rps (>= $TRAFFIC_BOT_RPS_WARN) - disturbing to cluster (top: $topa)"
        elif [ "${T_CNT[overall]}" -ge 200 ] && awk -v a="$cnt" -v b="${T_CNT[overall]}" -v p="$TRAFFIC_BOT_PCT_NOTE" 'BEGIN{exit !(100*a/b>=p)}'; then
          note "[$st] bots are $(awk -v a="$cnt" -v b="${T_CNT[overall]}" 'BEGIN{printf "%.1f", 100*a/b}')% of all traffic (>= ${TRAFFIC_BOT_PCT_NOTE}%; top: $topa)"
        fi
      fi
    done
    # client IP concentration (only meaningful when real client IPs reach nginx; behind a cloud LB
    # without proxy-protocol/real-ip all requests appear as few internal LB addresses - a private top IP means
    # exactly that, even when a few scanners hit the node public IPs directly and add stray source IPs)
    distinct_ips="$(awk -F'\t' '$1=="overall"{print $6}' "$per" | sort -u | wc -l | tr -d '[:space:]')"
    topip="$(awk -F'\t' '$1=="overall"{print $6}' "$per" | sort | uniq -c | sort -rn | head -1)"
    tipc="$(awk '{print $1}' <<<"$topip")"; tip="$(awk '{print $2}' <<<"$topip")"
    case "$tip" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) lbhop=1;; *) lbhop=0;; esac
    if [ "$distinct_ips" -le 3 ]; then
      echo "  [$st] client IPs not assessable: only $distinct_ips distinct source IP(s) visible (LB hides real clients)"
    elif [ "$lbhop" = "1" ]; then
      echo "  [$st] client IPs not assessable: $tipc/$total requests arrive via the internal LB address $tip; the other $((distinct_ips - 1)) source IP(s) hit the nodes directly"
    else
      if awk -v a="$tipc" -v b="$total" -v p="$TRAFFIC_TOPIP_PCT_NOTE" 'BEGIN{exit !(100*a/b>=p)}'; then
        note "[$st] single client $tip produced $tipc/$total requests ($(awk -v a="$tipc" -v b="$total" 'BEGIN{printf "%.1f", 100*a/b}')% >= ${TRAFFIC_TOPIP_PCT_NOTE}%)"
      else
        ok "[$st] top client IP $tip within limits ($tipc/$total requests)"
      fi
    fi
    # controller log noise
    if [ "${ctlerr:-0}" -gt "$TRAFFIC_CTL_ERR_NOTE" ]; then
      topmsg="$(grep -E '^[WE][0-9]{4}' "$raw" | awk '{$1="";$2="";$3="";print}' | sort | uniq -c | sort -rn | head -1 | sed 's/^ *//')"
      note "[$st] ingress controller logged $ctlerr warning/error lines in ${TRAFFIC_WINDOW_MIN}m (> $TRAFFIC_CTL_ERR_NOTE); top: $topmsg"
    else
      ok "[$st] ingress controller warning/error lines in window: ${ctlerr:-0}"
    fi
    unset T_CNT
  done
fi

# ----------------------------------------------------------------------------------------------------- summary -----
echo
echo "${c_blu}================================= SUMMARY =================================${c_off}"
echo "probes OK: $N_OK   notices: $N_NOTE   warnings: $N_WARN   criticals: $N_CRIT"
if [ "${#ISSUES[@]}" -gt 0 ]; then
  echo
  echo "All detected issues (CRITs first, then WARNs, then NOTEs - insertion order within each):"
  for sev in 1 2 3; do
    for idx in "${!ISSUES[@]}"; do
      [ "${ISSUES_SEV[$idx]}" = "$sev" ] && echo "  ${ISSUES[$idx]}"
    done
  done
fi
echo
if [ "$N_CRIT" -gt 0 ]; then echo "${c_red}VERDICT: CRITICAL issues present${c_off}"; exit 3
elif [ "$N_WARN" -gt 0 ]; then echo "${c_yel}VERDICT: warnings present${c_off}"; exit 2
elif [ "$N_NOTE" -gt 0 ]; then echo "${c_blu}VERDICT: healthy with notices${c_off}"; exit 1
else echo "${c_grn}VERDICT: fully healthy${c_off}"; exit 0
fi
