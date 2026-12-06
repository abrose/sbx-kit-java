# sbx-kit-java

A schema 3 mixin layer of sbx-stack. It installs one or more JDKs of a chosen vendor and an optional system Maven in a
sandbox on the base image `sbx-stack-base`, at create time, and makes Java and Maven work through the sbx proxy. The
project file picks the versions, the vendor and the Maven version through kit args.

## What it does

- **Install (root):** for each entry of `javaVersions`, the hook asks the foojay Disco API (`api.foojay.io`) for the
  Linux aarch64 glibc JDK of the `distribution`, downloads it, checks its sha256, and installs it at
  `/opt/java/<distribution>-<java_version>`. A JDK that is already there is kept. No sha256, no install: the create
  fails with the reason in the log.
- **Links:** `/opt/java/<entry>` for each entry (`/opt/java/25`, `/opt/java/21`), `/opt/java/current` for the first
  entry, and `/usr/local/bin/<tool>` for each tool of the default JDK. `JAVA_HOME` is `/opt/java/current`.
- **Toolchains (agent):** `~/.m2/toolchains.xml` lists every JDK of the list, so a module on another version builds in
  the same sandbox.
- **Maven (optional):** `mavenVersion` installs `apache-maven-<version>` from Maven Central at `/opt/maven/<version>`,
  sha512 checked, and links `mvn`. Without it, projects use their Maven wrapper (`./mvnw`).
- **Trust (root, each start):** the authority of the sbx proxy goes into the `cacerts` of each JDK (alias
  `sbx-proxy`), and is replaced when it changes.
- **Proxy (agent, each start):** `~/.m2/settings.xml` gets the proxy of this sandbox from `HTTPS_PROXY` and
  `NO_PROXY`.
- **Agent context:** the agent learns the installed versions and links, how to build on another version, and what a
  403 of the proxy means.
- **Log:** `/var/log/sbx-java.log`: resolved versions, download hosts, checksums, kept JDKs, skipped files.

A feature version (`21`) takes the newest GA release at each create. An exact version (`21.0.5+11`) keeps one release:
it is the pin for a project that needs one.

## Use it

```yaml
# sbxenv.yaml of a project
kits:
  - docker.io/docker/sbx-kit-claude:latest
  - source: git+https://github.com/OWNER/sbx-kit-java.git   # newest commit of main; add #ref=<40-hex sha> to keep one
    args:
      javaVersions: "25,21"      # the first is the default
      distribution: temurin
      mavenVersion: ""           # "3.9.11" for a system mvn
  - git+https://github.com/OWNER/sbx-kit-docker.git          # for Testcontainers
sandboxOptions:
  template: sbx-stack-base:0
  pullPolicy: never
  skills: "off"
```

A git source needs the sbx user setting `kit.allowedSources` to allow it.

## Args

| Arg | Default | What |
|---|---|---|
| `javaVersions` | `"25"` | Comma list of feature versions (`21`) or exact versions (`25.0.5.1+2`). The first is the default |
| `distribution` | `temurin` | `temurin`, `zulu`, `graalvm_community`, `sap_machine` or `microsoft`: the vendor of every JDK of the list |
| `mavenVersion` | `""` | Empty: the Maven wrapper only. An exact version (`3.9.11`): a system `mvn` too. Maven Central names a release candidate as its "release", so the kit takes no "latest" |
| `javaHome` | `/opt/java/current` | Sets `JAVA_HOME`. Not meant to change: schema 3 sets an env variable only through an arg |

## Network rules

| Phase | Host | Methods | For |
|---|---|---|---|
| install | `api.foojay.io` | `GET`, `HEAD` | a version to a download URL and checksum |
| install | `github.com`, `release-assets.githubusercontent.com` | `GET`, `HEAD` | `temurin`, `graalvm_community`, `sap_machine` |
| install | `cdn.azul.com` | `GET`, `HEAD` | `zulu` |
| install | `aka.ms`, `download.visualstudio.microsoft.com` | `GET`, `HEAD` | `microsoft` |
| install | `repo.maven.apache.org` | `GET`, `HEAD` | the system Maven |
| runtime | `repo.maven.apache.org` | `GET`, `HEAD` | the Maven wrapper and every dependency; a deploy gets 403 |

Every install host is open at the create of every project with the kit, whatever the `distribution`: an arg cannot
switch a rule. The vendor hosts and the Disco API are closed while the agent works: nothing downloads a JDK then.

## Java, Maven and the sbx proxy

Every connection of a sandbox goes through the sbx proxy, which signs HTTPS with its own authority.

- sbx sets `JAVA_TOOL_OPTIONS` with the proxy host and port, so a JVM finds the proxy by itself. The kit does not
  touch the variable. Each JVM prints `Picked up JAVA_TOOL_OPTIONS` on stderr: a script that parses `java -version`
  must skip that line.
- A JVM trusts only the `cacerts` of its own JDK. Without the proxy authority there, every HTTPS request fails with
  `PKIX path building failed`. The kit imports it at each start.
- Maven 3.9 ignores the proxy of `JAVA_TOOL_OPTIONS`. It needs a `<proxy>` in `settings.xml`, which the kit writes at
  each start.
- The kit owns `~/.m2/settings.xml` and `~/.m2/toolchains.xml` only while they have the line
  `<!-- sbx-kit-java: managed, rewritten at each start -->`. A file without it stays as it is, with a log line. An own
  `settings.xml` needs its own `<proxy>` entries, or Maven cannot reach Central.

## Limits

- **Gradle:** its wrapper and plugins need `services.gradle.org` and `plugins.gradle.org` at runtime. A separate kit
  when a project needs it.
- **Vendors:** Corretto and Liberica are out: the Disco API gives no sha256 for them. Oracle JDK is out: its license
  differs by version.
- **Registries:** Maven Central only, without login. A build plugin that downloads from another host (for example
  `nodejs.org`) gets a 403. Such a host needs a kit with a rule, never a rule added on the spot.
- **No change while the agent works:** a version that is not in the list needs a change of the project file and a new
  sandbox. No `.java-version`, SDKMAN or mise.
- **Java 11 and newer:** an entry below 11 fails the create. Java 8 has another layout (`jre/lib/security/cacerts`,
  `JAVA_VERSION="1.8.0_..."`), which the trust and toolchains hooks do not read.
- **aarch64 only:** the sandboxes run on arm64 Macs.
- **One vendor per list:** every JDK of `javaVersions` comes from the same `distribution`.

## Check

```bash
sbx kit validate .
bash tests/check.sh
bash tests/check.sh dist zulu
bash tests/check.sh boot
```

| Mode | Sandbox | What it proves | Time (2026-12-06) |
|---|---|---|---|
| `main` | `check-java` | Temurin 25 and 21, Maven 3.9.11, the test app with `./mvnw` and a module on 21 through toolchains, trust and proxy, a 403 for a deploy, the policy log, owner files, stop and start, a template, a failing create | ~80 s |
| `dist <distribution>` | `check-java-dist` | one other vendor, Java 25: its `release` file, a checked sha256, a Java HTTPS request | ~20 s |
| `boot` | `check-java-boot` | a Spring Boot 4.1 service with a Testcontainers test on `postgres:16-alpine`, with the local `../../sbx-kit-docker` beside this kit | ~40 s |

- Each mode creates its sandbox from a file in `tests/` on the base image `sbx-stack-base`, asserts with `sbx exec`,
  and removes it. Run `build.sh` in `sbx-stack-base` first.
- `main` also saves and removes the template `check-java:tpl`.
- Run `dist` for each of the five vendors before a release of the kit.
- `boot` gives `sbx-kit-docker` the mirror port 29597, where no mirror runs: pulls go to Docker Hub directly, and the
  owner's mirror stays untouched.

## License

MIT, see `LICENSE`.
