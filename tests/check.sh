#!/usr/bin/env bash
# The kit in a real sandbox. Usage: tests/check.sh [main | dist <distribution> | boot]
#   main  check-java: temurin 25 and 21, Maven, the test app, repeat runs, a template, a failing create (~6 min)
#   dist  check-java-dist: one other vendor, Java 25 (~2 min); run it for each vendor before a release
#   boot  check-java-boot: Spring Boot 4.1 and Testcontainers, with ../../sbx-kit-docker (~5 min)
# The single-quoted check commands expand in the sandbox's shell, in the workspace, not here.
# shellcheck disable=SC2016
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-main}
dist=
template=check-java:tpl
kit_args=()
extra_files=()
case $mode in
  main)
    name=check-java
    env_file=$repo/tests/sbxenv.yaml
    ;;
  dist)
    dist=${2:-}
    case $dist in
      temurin | zulu | graalvm_community | sap_machine | microsoft) ;;
      *)
        echo "usage: tests/check.sh dist temurin|zulu|graalvm_community|sap_machine|microsoft" >&2
        exit 2
        ;;
    esac
    name=check-java-dist
    env_file=$repo/tests/sbxenv-dist.yaml
    kit_args=(--kit-arg "distribution=$dist")
    ;;
  boot)
    name=check-java-boot
    env_file=$repo/tests/sbxenv-boot.yaml
    ;;
  *)
    echo "usage: tests/check.sh [main | dist <distribution> | boot]" >&2
    exit 2
    ;;
esac
log=$(mktemp)
fails=0

remove_sandbox() {
  sbx env rm --force --no-input --name "$name" "$env_file" ${extra_files[@]+"${extra_files[@]}"} >/dev/null 2>&1 || true
}

cleanup() {
  remove_sandbox
  sbx env rm --force --no-input --name check-java-bad "$env_file" >/dev/null 2>&1 || true
  sbx template rm --force "$template" >/dev/null 2>&1 || true
  rm -f "$log"
}
trap cleanup EXIT

pass() { echo "PASS $1"; }

fail() {
  echo "FAIL $1"
  fails=$((fails + 1))
}

# check <what> <command>: the command runs in the sandbox, in the workspace
check() {
  local what=$1
  shift
  if sbx exec "$name" sh -c "$*" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

# mac <what> <command...>: the command runs on the Mac
mac() {
  local what=$1
  shift
  if "$@" >>"$log" 2>&1; then
    pass "$what"
  else
    fail "$what"
  fi
}

create() {
  if ! sbx env create --force --no-input --name "$name" ${kit_args[@]+"${kit_args[@]}"} "$env_file" \
    ${extra_files[@]+"${extra_files[@]}"} >>"$log" 2>&1; then
    tail -20 "$log"
    echo "FAIL create $name"
    exit 1
  fi
}

# A Java HTTPS request with no options: the proxy comes from JAVA_TOOL_OPTIONS (sbx), the trust from cacerts (kit).
# tests/app/H.java is in the workspace of main and dist.
java_https='java H.java'

# policy_check <host:port>: the policy log of this run allowed the host, and blocked nothing beyond the known
# harmless ones. The Claude kit's apt refresh is blocked in every sandbox (plain HTTP, and with sbx v0.55.0 its SRV
# lookup of the proxy); every other blocked host is a finding.
policy_check() {
  local policy blocked
  policy=$(sbx policy log "$name" --json --limit 0 2>>"$log" || true)
  if jq -e --arg since "$since" --arg host "$1" \
    '[.allowed[]? | select(.last_seen[0:19] >= $since) | .host] | index($host) != null' <<<"$policy" >/dev/null 2>&1; then
    pass "the policy log of this run allowed $1"
  else
    fail "the policy log of this run allowed $1"
  fi
  blocked=$(jq -r --arg since "$since" '[.blocked[]? | select(.last_seen[0:19] >= $since) | .host
    | select(. != "deb.debian.org:80" and . != "dhi.io:80" and . != "_http._tcp.gateway.docker.internal")] | unique
    | join(" ")' <<<"$policy" 2>>"$log" || true)
  if [ -z "$blocked" ]; then
    pass "the network policy blocks nothing the kit needs"
  else
    fail "the network policy blocks: $blocked"
  fi
}

# main: temurin 25 and 21, Maven 3.9.11, the test app, repeat runs, owner files, a template, a failing create
main_checks() {
check "java 25 of temurin is the default" \
  'grep -q "^JAVA_VERSION=\"25" /opt/java/current/release && grep -qi temurin /opt/java/current/release'
check "JAVA_HOME is /opt/java/current" '[ "$JAVA_HOME" = /opt/java/current ]'
check "java and javac are on PATH" 'java -version && javac -version'
check "the agent context names the toolchain links, CLAUDE.md names the kit" \
  'grep -q "JAVA_HOME=/opt/java/" ~/.claude/kits-agent-context/sbx-kit-java.md && grep -q "Java" ~/.claude/CLAUDE.md'
check "the log names the resolved version and a checked sha256" 'grep -q "sha256 ok" /var/log/sbx-java.log'

check "every entry has its link" 'test -x /opt/java/25/bin/java && test -x /opt/java/21/bin/java'
check "an exact entry links that release" \
  'test -x "/opt/java/25.0.5.1+2/bin/java" && grep -q "^JAVA_VERSION=\"25.0.5.1\"" "/opt/java/25.0.5.1+2/release"'
check "the first entry stays the default" 'grep -q "^JAVA_VERSION=\"25" /opt/java/current/release'
check "toolchains.xml lists 25 and 21 with the marker" \
  'grep -q "sbx-kit-java: managed" ~/.m2/toolchains.xml && grep -q "<version>25</version>" ~/.m2/toolchains.xml && grep -q "<version>21</version>" ~/.m2/toolchains.xml'
check "Maven runs on 21 when JAVA_HOME says so" 'JAVA_HOME=/opt/java/21 ./mvnw -v | grep -q "Java version: 21"'

check "mvn is Maven 3.9.11" 'mvn -v | grep -q "Apache Maven 3.9.11"'
check "the log has a checked sha512 for Maven" 'grep -q "sha512 ok apache-maven-3.9.11" /var/log/sbx-java.log'

check "a Java HTTPS request with no options reaches Central" "$java_https"
check "the cacerts of each JDK hold the proxy authority once" \
  'for j in /opt/java/25 /opt/java/21; do
     [ "$($j/bin/keytool -list -cacerts -storepass changeit 2>/dev/null | grep -c "^sbx-proxy,")" -eq 1 ] || exit 1
   done'
# A changed authority (another sbx version, a rotation) must replace the old one: put a stand-in authority under
# the alias, run the hook, and Java must reach Central again.
check "the trust hook replaces a changed authority" \
  'k=/opt/java/25/bin/keytool; d=$(mktemp -d) &&
   $k -genkeypair -keystore $d/o.p12 -storepass changeit -alias o -dname CN=other -keyalg EC -validity 1 2>/dev/null &&
   $k -exportcert -rfc -keystore $d/o.p12 -storepass changeit -alias o -file $d/other.pem 2>/dev/null &&
   sudo $k -delete -cacerts -storepass changeit -alias sbx-proxy 2>/dev/null &&
   sudo $k -importcert -noprompt -cacerts -storepass changeit -alias sbx-proxy -file $d/other.pem 2>/dev/null &&
   ! '"$java_https"' 2>/dev/null &&
   sudo env PROXY_CA_CERT_B64="$PROXY_CA_CERT_B64" /usr/local/bin/sbx-java-trust 2>/dev/null &&
   '"$java_https"' && ! grep -q "import into .* failed" /var/log/sbx-java.log'
check "settings.xml has the proxy of this sandbox and the marker" \
  'h=${HTTPS_PROXY#*://}; h=${h%%:*}; grep -q "sbx-kit-java: managed" ~/.m2/settings.xml && grep -q "<host>$h</host>" ~/.m2/settings.xml'
check "the wrapper builds and tests the app" './mvnw -B -q verify'
# before the deploy, which must be blocked
policy_check repo.maven.apache.org:443
check "a deploy to Central fails at the proxy" \
  '[ "$(curl -s -o /dev/null -w "%{http_code}" -X PUT https://repo.maven.apache.org/maven2/probe/x/1/x-1.jar)" = 403 ]'

# The install hosts are closed after the create, so a run of the hook at runtime fails, and says why. Without the
# proxy env curl gets no connection at all (F42).
check "the hook at runtime: the proxy's 403 is named, no proxy is 'unreachable', neither is a missing package" \
  '! sudo /usr/local/bin/sbx-java-install 25 temurin "" && grep -q "the Disco API answers 403 for temurin 25" /var/log/sbx-java.log &&
   ! sudo env -u HTTPS_PROXY -u https_proxy -u HTTP_PROXY -u http_proxy /usr/local/bin/sbx-java-install 25 temurin "" &&
   grep -q "the Disco API is unreachable for temurin 25" /var/log/sbx-java.log &&
   ! grep -q "no temurin package for 25" /var/log/sbx-java.log &&
   [ "$(head -2 /opt/java/.entries)" = "$(printf "25\n21")" ] && /opt/java/current/bin/java -version'
check "an owner settings.xml without the marker is left as it is" \
  'printf "<settings><!-- mine --></settings>\n" >~/.m2/settings.xml && /usr/local/bin/sbx-java-m2 settings &&
   grep -q "<!-- mine -->" ~/.m2/settings.xml && grep -q "settings.xml has no marker of the kit, left as it is" /var/log/sbx-java.log'
check "an owner toolchains.xml without the marker is left as it is" \
  'printf "<toolchains><!-- mine --></toolchains>\n" >~/.m2/toolchains.xml &&
   /usr/local/bin/sbx-java-m2 toolchains && grep -q "<!-- mine -->" ~/.m2/toolchains.xml &&
   grep -q "toolchains.xml has no marker of the kit, left as it is" /var/log/sbx-java.log'
# give the files back to the kit
check "the kit writes both files again once they are gone" \
  'rm ~/.m2/settings.xml ~/.m2/toolchains.xml && /usr/local/bin/sbx-java-m2 settings && /usr/local/bin/sbx-java-m2 toolchains &&
   grep -q "sbx-kit-java: managed" ~/.m2/settings.xml && grep -q "<version>21</version>" ~/.m2/toolchains.xml'

count() { sbx exec "$name" sh -c "grep -c '$1' /var/log/sbx-java.log || true" 2>>"$log" | tr -d '[:space:]'; }
for round in 1 2; do
  wrote=$(count 'wrote /home/agent/.m2/settings.xml')
  sbx stop "$name" >>"$log" 2>&1
  check "stop and start $round: the authority once, settings.xml written again, java and JAVA_HOME intact" \
    '[ "$(keytool -list -cacerts -storepass changeit 2>/dev/null | grep -c "^sbx-proxy,")" -eq 1 ] &&
     [ "$(grep -c "has the proxy authority" /var/log/sbx-java.log)" -ge '"$((round * 2))"' ] &&
     ! grep -q "import into .* failed" /var/log/sbx-java.log &&
     [ "$(grep -c "wrote /home/agent/.m2/settings.xml" /var/log/sbx-java.log)" -eq '"$((wrote + 1))"' ] &&
     java -version && [ "$JAVA_HOME" = /opt/java/current ] && test -x /opt/java/21/bin/java'
done

# A sandbox from a template keeps the VM disk and runs every install hook again, with the install rules open: the
# hook must find its JDKs and Maven and download nothing.
downloads=$(count 'sha256 ok')
sbx stop "$name" >>"$log" 2>&1
mac "the sandbox is saved as a template" sbx template save "$name" "$template"
remove_sandbox
extra_files=("$repo/tests/from-template.yaml")
create
check "a sandbox from the template keeps its JDKs and Maven: no download, the log says kept" \
  '[ "$(grep -c "sha256 ok" /var/log/sbx-java.log)" -eq '"$downloads"' ] &&
   grep -q "kept /opt/java/temurin-25" /var/log/sbx-java.log && grep -q "kept /opt/maven/3.9.11" /var/log/sbx-java.log &&
   java -version && mvn -v && '"$java_https"
remove_sandbox
extra_files=()
mac "the template is removed" sbx template rm --force "$template"

# A bad list entry fails the create, and the output says why: an unknown version (the API answers 400), an exact
# version with no release (200, no package), a version older than the kit supports.
bad_create javaVersions=99 "no temurin package for 99"
bad_create "javaVersions=21.0.5+99" "no temurin package for 21.0.5+99"
bad_create javaVersions=8 "Java 8 is out: the kit supports Java 11 and newer"
}

# bad_create <kit arg> <text>: a create of check-java-bad with the arg must fail, and its output must hold the text
bad_create() {
  local bad
  if bad=$(sbx env create --force --no-input --name check-java-bad --kit-arg "$1" "$env_file" 2>&1); then
    fail "a create with $1 fails"
  else
    pass "a create with $1 fails"
  fi
  printf '%s\n' "$bad" >>"$log"
  mac "its output says: $2" grep -qF "$2" <<<"$bad"
  sbx env rm --force --no-input --name check-java-bad "$env_file" >>"$log" 2>&1 || true
}

# dist <distribution>: one other vendor, Java 25. The vendor's word in the release file, a checked sha256 (from the
# API or from its checksum_uri), and the proxy authority in its cacerts.
dist_checks() {
  local word
  case $dist in
    temurin) word="Eclipse Adoptium" ;;
    zulu) word=Azul ;;
    graalvm_community) word=GraalVM ;;
    sap_machine) word=SAP ;;
    microsoft) word=Microsoft ;;
  esac
  check "java -version of $dist works" 'java -version'
  check "the agent context names the toolchain links, CLAUDE.md names the kit" \
    'grep -q "JAVA_HOME=/opt/java/" ~/.claude/kits-agent-context/sbx-kit-java.md && grep -q "Java" ~/.claude/CLAUDE.md'
  # grep, not ".": the release file of GraalVM has an unquoted JSON line that sh cannot source
  check "the release file names $word" 'grep -q "^IMPLEMENTOR=\".*'"$word"'" /opt/java/current/release'
  check "the log has a checked sha256 for $dist" 'grep -q "sha256 ok '"$dist"' 25" /var/log/sbx-java.log'
  check "a Java HTTPS request with no options reaches Central" "$java_https"
  policy_check repo.maven.apache.org:443
}

# boot: a Spring Boot 4.1 service with a Testcontainers test on postgres, with sbx-kit-docker beside this kit
boot_checks() {
  check "the Spring Boot service builds and its Testcontainers test passes" './mvnw -B -q verify'
  check "the test ran against postgres, not skipped" \
    'grep -q "tests=\"1\"" target/surefire-reports/TEST-probe.boot.BootApplicationTest.xml &&
     grep -q "skipped=\"0\"" target/surefire-reports/TEST-probe.boot.BootApplicationTest.xml &&
     docker images --format "{{.Repository}}:{{.Tag}}" | grep -qx postgres:16-alpine'
  policy_check repo.maven.apache.org:443
}

mac "the kit is valid" sbx kit validate "$repo"
# sbx keeps the policy log of a removed sandbox under its name: only entries after this create count.
since=$(date +%Y-%m-%dT%H:%M:%S)
create
"${mode}_checks"

if [ "$fails" -ne 0 ]; then
  mkdir -p "$repo/scratchpad"
  cp "$log" "$repo/scratchpad/check.log"
fi

remove_sandbox
mac "no sandbox check-java* is left" sh -c "! sbx ls 2>/dev/null | grep -q check-java"
mac "no template check-java is left" sh -c "! sbx template ls 2>/dev/null | grep -q check-java"

[ "$fails" -eq 0 ]
