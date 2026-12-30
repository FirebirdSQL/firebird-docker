# Architecture Decisions

Decisions made during the v2 rewrite, with rationale.

## D-001: Single Dockerfile.template

**Decision:** Replace 4 per-distro templates with a single parameterized `src/Dockerfile.template`.

**Rationale:** The old templates were nearly identical, differing only in base image, ICU package, and extra packages. Distro-specific config is now in `assets.json` `config.distros` and injected via `{{VAR}}` placeholders.

## D-002: Safe template expansion

**Decision:** Replace `Expand-Template` (which used `$ExecutionContext.InvokeCommand.ExpandString`) with `{{VAR}}` string replacement.

**Rationale:** `ExpandString` evaluates arbitrary PowerShell expressions, creating a code injection risk. The new `Expand-TemplateFile` function only replaces `{{KEY}}` with values from a hashtable — no expression evaluation.

## D-003: Tag algorithm

**Decision:** Deterministic tag generation via `Get-ImageTags` function with parameters: Version, Distro, IsLatestOfMajor, IsLatestOverall, DefaultDistro.

**Tags produced:**
- Always: `{version}-{distro}` (e.g. `5.0.3-bookworm`)
- If latest of major: `{major}-{distro}` (e.g. `5-bookworm`)
- If latest overall: `{distro}` (e.g. `bookworm`)
- Default distro only: `{version}`, `{major}`, `latest`

**Rationale:** Every image has a fully-qualified immutable tag. The `-{distro}` suffix (Issue #34) enables pulling specific OS variants. Only the default distro gets bare tags to avoid confusion.

## D-004: Tini as PID 1

**Decision:** Install `tini` in the image and use `ENTRYPOINT ["tini", "--"]` instead of running entrypoint.sh as PID 1.

**Rationale:** Shell scripts don't handle signals properly as PID 1 (no zombie reaping, inconsistent SIGTERM forwarding). Tini is the standard solution, weighing ~20KB.

## D-005: STOPSIGNAL SIGTERM

**Decision:** Set `STOPSIGNAL SIGTERM` in the Dockerfile.

**Rationale:** Firebird's fbguard/firebird processes handle SIGTERM for graceful shutdown. Docker's default is also SIGTERM, but being explicit documents the intent.

## D-006: SQL injection prevention in entrypoint.sh

**Decision:** Escape single quotes in passwords via `escape_sql_string()` before interpolating into SQL.

**Rationale:** Passwords like `it's_me` would break SQL syntax or enable injection. The function doubles single quotes (`'` → `''`), which is the standard SQL escape.

## D-007: blockedVariants in assets.json

**Decision:** Use a `blockedVariants` config map to exclude incompatible version+distro combinations (e.g. FB3 on Noble).

**Rationale:** Firebird 3 depends on `libncurses5`, which was removed from Ubuntu Noble. Rather than special-casing in code, we declare blocked combinations in config.

**Amended by D-017** for the FB3 + (Noble | Trixie) carve-out: the mechanism remains, but the FB3 entries have been cleared and the missing dependency is now provisioned in the template.

## D-008: Fork CI scope — latest release per major version

**Decision:** On forks (non-official repo, non-`workflow_dispatch`), CI builds and tests only the latest release of each major Firebird version (e.g. 5.0.3, 4.0.6, 3.0.13). The official repository always performs a full build of all versions.

**Rationale:** A full matrix (17 versions × 4 distros × 2 arches) takes 17+ minutes on forks where contributors verify a single change. The latest of each major is sufficient to catch regressions across the version range. The official repo and manual `workflow_dispatch` runs always build everything. Controlled via the `LatestPerMajor` switch in `firebird-docker.build.ps1`.

## D-009: No QEMU in CI

**Decision:** Build only the host architecture locally and in CI. Multi-arch manifests are created during publish using native runners.

**Rationale:** QEMU builds are 5-10x slower and unreliable. When ARM64 runners are available, they build natively.

## D-010: PSFirebird for release discovery

**Decision:** Use the `PSFirebird` PowerShell module (`Find-FirebirdRelease`, `Find-FirebirdSnapshotRelease`) instead of custom GitHub API calls.

**Rationale:** Centralizes Firebird release parsing, SHA256 verification, and snapshot discovery. Published on PSGallery as `PSFirebird` v1.0.0+.

## D-011: Snapshot images

**Decision:** Daily snapshot builds from `master` (FB6) and `v5.0-release` branches, tagged as `{major}-snapshot`.

**Rationale:** Pre-release testing is valuable for the community. Snapshot tags are clearly distinguished and never collide with release tags.

## D-012: Trixie as default distro

**Decision:** The `defaultDistro` in `assets.json` is `trixie` (Debian 13). Bare tags (`5.0.4`, `5`, `latest`) resolve to the Trixie variant.

**Rationale:** Trixie is the current Debian stable — it ships newer library versions (libicu76, OpenSSL 3.x, glibc 2.41) that match what a fresh deployment would pull elsewhere. Bookworm remains available as `*-bookworm` tags for users who prefer the previous LTS for production stability. Users who want to pin should use the explicit `*-bookworm` tags; the bare tags move forward with Debian stable.

## D-013: Digest-based multi-arch assembly

**Decision:** Use `docker buildx` with `push-by-digest=true` to push per-arch images without creating any staging tags. Multi-arch manifests are assembled via `docker buildx imagetools create` from raw SHA256 digests.

**Rationale:** The previous approach pushed staging tags (`firebird:tag-amd64`, `firebird:tag-arm64`) into the main Docker Hub package, polluting it with implementation artifacts. The digest-based approach — used by major projects like `postgres`, `nginx`, and `redis` — keeps the registry clean. Image digests are passed between GitHub Actions jobs via artifacts.

## D-014: Generated Dockerfiles are tracked in git

**Decision:** The `generated/` directory is committed to the repository. After a successful publish, a workflow job (`update-repo`) regenerates the Dockerfiles and README and auto-commits any changes with `[skip ci]`.

**Rationale:** README links to per-variant `Dockerfile`s (e.g. `generated/5.0.4/trixie/Dockerfile`) need valid targets on GitHub. Keeping the output in git guarantees the links work without requiring contributors to regenerate locally. Auto-commit prevents drift: the committed files always reflect the last successful publish. Contributors must not edit `generated/` by hand — run `Invoke-Build Prepare` to regenerate. The `[skip ci]` marker on the auto-commit prevents a trigger loop.

**Amended by D-018** for the `publish-fork.yaml` case: the auto-commit is now gated to the fork's default branch to prevent PR/feature branches from being polluted with fork-specific registry URLs.

## D-015: No ARM64 for Firebird 3.x / 4.x

**Decision:** The ARM64 discovery gate in `Update-Assets` is `$majorVersion -ge 5`. FB3 and FB4 are published as amd64-only, even though `.arm64.tar.gz` assets exist in their GitHub releases.

**Rationale:** The FB3/FB4 `.arm64.tar.gz` files are **Android builds with a misleading filename**, not Linux ARM64 — confirmed by asfernandes in [FirebirdSQL/firebird-docker#38](https://github.com/FirebirdSQL/firebird-docker/issues/38): "These are Android builds manually built by Alex. Names are very misleading. But better names were introduced in v5 only, as well Linux ARM* packages." Their internal layout reflects this (pre-extracted `firebird/` tree with `AfterUntar.sh`, no `install.sh`), which is why our Dockerfile template cannot consume them — but the deeper reason is that they are fundamentally the wrong binaries for a Linux container. No upstream packaging fix will change this for existing FB3/FB4 releases; any future "teach the template two install paths" workaround would install Android binaries on Linux and must be rejected. When FB3.x or FB4.x ships a future point release with a true Linux ARM64 bundle, the gate can be widened on a per-version basis.

## D-016: `init_db` pipes `*.sql` files into `isql` (does not redirect)

**Decision:** In `init_db()`, run plain SQL files as `cat "$f" | process_sql`, not `process_sql < "$f"`.

**Rationale:** `isql` reads stdin one byte per `read()` syscall (no stdio buffer is set up on stdin). With `cat | isql`, those byte-reads come from a kernel pipe (in-memory, lock-free). With `isql < file`, every byte-read goes through the regular-file path (i_rwsem, atime, FS layer). On native disk this is a ~25 % cost on init.d-driven schema loads; on layered or remote filesystems (Docker Desktop bind mounts on macOS/Windows, gRPC FUSE / virtiofs, NFS) per-syscall overhead amplifies it into 10×+ slowdowns — see [issue #40](https://github.com/FirebirdSQL/firebird-docker/issues/40). The pipe form is also consistent with the compressed cases (`*.sql.gz`, `*.sql.xz`, `*.sql.zst`) which already use a decompressor pipeline. `process_sql` itself stays redirect-friendly so callers other than `init_db` are unaffected.

## D-017: Re-enable Firebird 3 on Trixie and Noble via .deb side-load

**Decision:** Stop excluding `noble` and `trixie` from FB3 builds. Provision `libncurses5`/`libtinfo5` for FB3 by downloading the corresponding `.deb` files from the bookworm (for Trixie) and jammy (for Noble) archive pools and installing them with `dpkg -i`. Clears `blockedVariants["3"]`.

**Rationale:** D-007 declared FB3+Noble unsupportable because `libncurses5` had been dropped from Noble's apt sources, and chose a config-level block over template special-casing. Debian Trixie has since dropped the same packages, which would have required adding Trixie to the block list — defeating the intent of D-012 (Trixie as default distro). The FB3 binaries' only remaining unresolved dependencies on Trixie/Noble are `libncurses.so.5` and `libtinfo.so.5` (verified by `ldd`); the corresponding `.deb` files are still served by the bookworm and jammy archive pools and install cleanly. The workaround is localized to one `RUN` block in the template, gated on `FIREBIRD_MAJOR == 3` and keyed off `/etc/os-release`. Supersedes the FB3 + (Noble | Trixie) clause of D-007. See [issue #42](https://github.com/FirebirdSQL/firebird-docker/issues/42).

Also adds `tzdata` to Noble's distro `extraPackages` (matching Jammy). FB3 relies on libc `localtime()` for the `TZ` env var, which requires `/usr/share/zoneinfo` — the Ubuntu Noble base image, like Jammy, ships without it. FB4+ embeds its own zoneinfo and is unaffected, which is why the gap surfaced only when re-enabling FB3 builds on Noble.

**Amended by D-023** for Noble: the `.deb` files now come from Launchpad instead of the jammy archive pool. For Trixie, the files are downloaded over HTTPS and verified by SHA-256, against the `Packages` index of `bookworm`.

## D-018: publish-fork auto-commit is gated to the fork's default branch

**Decision:** The `update-repo` job in `publish-fork.yaml` only commits and pushes regenerated `generated/` and `README.md` when running on the fork's default branch (`github.event.repository.default_branch`). Dispatches on PR or feature branches still run `Invoke-Build Prepare` and `Invoke-Build Update-Readme` (so a template-substitution regression still fails the workflow) but skip the `git commit` / `git push`. Amends D-014 for the publish-fork case; `publish.yaml` (the official-repo publish) is unchanged.

**Rationale:** `publish-fork.yaml` passes `-Registry 'ghcr.io/<owner>'` to `Update-Readme`, which substitutes the fork's registry into the README table header. The previous unguarded auto-commit pushed that fork-specific README back to whatever branch was dispatched, including branches with open upstream PRs — directly polluting the PR diff with content that must not land upstream, and breaking GitHub's linear rebase when the upstream master had its own concurrent `README.md` changes (observed during PR #43, which required a force-pushed clean rebase to unblock). Branch-gating preserves D-014's "generated/ tracked in git" invariant on the fork's default branch while keeping PR/feature branches diff-clean against upstream. Confines the `-Registry` rewrite to the only place the fork wants it (its own showcased README on `master`).

## D-019: FB3 library provisioning runs before the Firebird installer

**Decision:** The FB3-only `libtommath.so.0` symlink and the `libncurses5`/`libtinfo5` provisioning (D-017) run inside the main `RUN` step, after the prerequisite `apt-get install` and before `./install.sh -silent`. They are no longer separate `RUN` steps after the install. Amends the placement described in D-017; the provisioning logic itself is unchanged.

**Rationale:** The FB3 installer sets the generated SYSDBA password with `gsec -add sysdba -pw <password>`, and then writes that password to `/opt/firebird/SYSDBA.password`. FB3's `gsec` (and `libfbclient`, `libSrp.so`) link against `libtommath.so.0` and `libncurses.so.5`/`libtinfo.so.5`. With the libraries provisioned only after the install, `gsec` failed with `error while loading shared libraries: libtommath.so.0`; the installer's `runSilent` wrapper printed the error and carried on. The image therefore shipped the tarball's pristine `security3.fdb` — no Srp user, no `PLG$SRP` table — alongside a `SYSDBA.password` file holding a password that was never set. Any Srp login then failed with the misleading `Install incomplete, please read the Compatibility chapter in the release notes for this version`. The defect stayed hidden because `FIREBIRD_ROOT_PASSWORD` (used in every documented example) and `FIREBIRD_USER` both go through the Srp user manager at container start, which creates the missing structures. The test suite now covers the stock, no-environment container. FB4+ is unaffected: its binaries' dependencies are satisfied by the prerequisite packages. See [issue #47](https://github.com/FirebirdSQL/firebird-docker/issues/47).

## D-020: Non-root capable image, root remains the default user

**Decision:** The image keeps running as `root` by default (no `USER` directive), but also supports running as `firebird` (UID 84) or as any UID with GID 0. Runtime-writable paths — `/opt/firebird` itself, `firebird.conf`, `firebird.log`, `fb_guard`, `replication.log`, `security*.fdb`, `/tmp/firebird` and `$FIREBIRD_DATA` — are owned by `firebird:0` with group permissions equal to owner permissions (`g=u`). Binaries, libraries and plugins stay owned by `root`. This is not a separation of privileges: whoever can write to `/opt/firebird` can also delete and recreate root-owned files directly in it, such as `databases.conf` and `plugins.conf`. The build fails if the `firebird` user does not have UID and GID 84: the installer asks for 84, but silently uses other values if they are taken. The installer's leftover lock and shared memory files in `/tmp/firebird` are removed at build time. Every local `isql` connection in the entrypoint names its user explicitly (`-user SYSDBA`, or `FIREBIRD_USER` in `process_sql`). The container stops on startup if a non-root user cannot write to `/opt/firebird` or `$FIREBIRD_DATA`, because the initialization would fail later with a less clear error.

**Rationale:** Requested in [issue #46](https://github.com/FirebirdSQL/firebird-docker/issues/46) (security policies requiring non-root containers; OpenShift). OpenShift's `restricted` SCC ignores the image's `USER` and injects a random UID with GID 0, so group-0 ownership is what makes it work, not a `USER` line (validated by the issue reporter on OKD 4.17 under `restricted-v2`, with Firebird 3, 4 and 5); owner `firebird` keeps `--user firebird` working with GID 84. Local (embedded) connections take the OS user name as the Firebird user: `root` is mapped to SYSDBA, but UID 84 becomes `FIREBIRD` and a random UID has no name at all, which made `CREATE USER` fail and changed database/object ownership. `$FIREBIRD_DATA` is a `VOLUME`, so its ownership must be set in the image layer. Changing the default to `USER firebird` was rejected for now: existing volumes and bind mounts contain root-owned databases which a non-root container cannot open, so it would break deployments on upgrade. It belongs in a major release with explicit release notes.

## D-021: Images ship without a SYSDBA password; the entrypoint sets one

**Decision:** The image build removes every SYSDBA credential: the Srp record, the `Legacy_Auth` record and `/opt/firebird/SYSDBA.password`. On start, when `FIREBIRD_ROOT_PASSWORD` is not set and SYSDBA has no record in the security database, the entrypoint generates a random 20-character alphanumeric password, writes it to `/opt/firebird/SYSDBA.password` in the installer's format, and sets it with `CREATE OR ALTER USER SYSDBA`. `FIREBIRD_RANDOM_ROOT_PASSWORD=false` skips the generation, which leaves SYSDBA without network access. An existing SYSDBA record is never changed unless `FIREBIRD_ROOT_PASSWORD` is set. When it is set and `FIREBIRD_USE_LEGACY_AUTH` is not `true`, the `Legacy_Auth` record of SYSDBA is removed.

**Rationale:** Credentials in an image are the same for every container and readable by anyone who can pull it. There were two: the Srp password generated by the Firebird installer at build time ([issue #48](https://github.com/FirebirdSQL/firebird-docker/issues/48)), and the `Legacy_Auth` password `masterkey`, which Firebird ships in its security database ([firebird#9295](https://github.com/FirebirdSQL/firebird/issues/9295)). The second one worked as soon as legacy authentication was enabled, even with a strong `FIREBIRD_ROOT_PASSWORD` if it was enabled without `FIREBIRD_USE_LEGACY_AUTH`. Removing both at build time protects every path, including containers that bypass the entrypoint.

- **Why "has no record" and not a checksum or a marker file:** a checksum of the security database was tried first. Opening the database is enough to change it, so derived images that touch it at build time, and containers killed during the first start, kept the shared password. A marker would reset the password of a persisted security database ([issue #5](https://github.com/FirebirdSQL/firebird-docker/issues/5), [issue #53](https://github.com/FirebirdSQL/firebird-docker/issues/53)) on every recreation. The record itself is the state that matters. If it cannot be read, the container stops.
- **Why the file is written before the password is set:** if the container is killed in between, SYSDBA still has no password and the next start generates another one. The reverse order could leave a password that nobody knows.
- **Why the removal happens in the same `RUN` as the installation:** no image layer contains the credentials. The installer leaves the server running with the security database locked, so the server is stopped first. The signal is repeated, because the guardian misses a `SIGTERM` that arrives just before it starts waiting for the server. The build fails if the server does not stop.
- **Why the `Legacy_Auth` record is removed with `FIREBIRD_ROOT_PASSWORD`:** security databases persisted from older images still have `masterkey`. Legacy-only clients that connect as SYSDBA need `FIREBIRD_USE_LEGACY_AUTH=true`.
- **Why the password is not printed:** container logs are often readable by more people than the container itself (log aggregators, CI output).
- **Why generating is the default:** requiring `FIREBIRD_ROOT_PASSWORD`, or making `false` the default, is stricter but breaks existing setups that read `SYSDBA.password`.
- **Trade-off:** the credentials are removed with a `DELETE` on the `PLG$SRP` and `PLG$USERS` tables, because `DROP USER SYSDBA USING PLUGIN Srp` fails on Firebird 4 and 5 in a direct connection to the security database. Firebird 6 keeps these tables in the schemas `PLG$SRP` and `PLG$LEGACY_SEC`, so the search path is set first. A SYSDBA user dropped on purpose from a persisted security database is created again, unless `FIREBIRD_RANDOM_ROOT_PASSWORD=false`.

## D-022: Bullseye images are no longer built

**Decision:** Debian 11 `bullseye` is removed from `config.distros` in `assets.json`, so no `*-bullseye` image is built, tested or published, and its `generated/` folders are deleted. The `*-bullseye` tags already on Docker Hub are kept as they are (no deletion). The README lists bullseye under "Discontinued distributions" and points to `trixie` (default) or `bookworm`.

**Rationale:** Debian 11 reached the end of its LTS period on 2026-08-31. Its packages are being moved off the main mirrors: the `bullseye-security` index on `deb.debian.org` still lists packages whose `.deb` files return 404, and `archive.debian.org` does not carry `bullseye-security` yet, so every bullseye build fails in `apt-get install`. Because the build stops at the first failed image, this also failed every CI run and hid the results of the other distributions. Even with working mirrors, new bullseye images would ship OpenSSL, curl and ICU without security updates. Deleting the published tags was rejected: it would break existing deployments that pin them, with no benefit. See [issue #50](https://github.com/FirebirdSQL/firebird-docker/issues/50).

## D-023: Noble `libncurses5`/`libtinfo5` come from Launchpad, verified by SHA-256

**Decision:** For FB3 on Noble, download the pinned jammy `libncurses5`/`libtinfo5` `.deb` files from `https://launchpad.net/ubuntu/+archive/primary/+files/` instead of `archive.ubuntu.com`, and verify their SHA-256 before installing. Amends D-017; the source of the Trixie packages is unchanged.

**Rationale:** `archive.ubuntu.com` only keeps the current version of a package. Each jammy `ncurses` security update removed the pinned `.deb` files, which then returned 404 and failed every FB3 Noble build. Because the build stops at the first failed image, this blocked the whole publish, including the weekly refresh of all other images (three consecutive runs in December 2026). Launchpad keeps superseded versions, so a pinned URL keeps working. The trade-off is that a new `ncurses` security update no longer announces itself by breaking the build: the pin must be bumped deliberately. The checksums match the `Packages` index of `jammy-security`.

## D-024: `Test` runs on the default distro

**Decision:** For each Firebird version, the `Test` task runs the test suite on the image of the default distro (`defaultDistro` in `assets.json`, currently `trixie`). The other distros are built but not tested. `-DistributionFilter` still selects a specific distro.

**Rationale:** `Test` used to pick the first distro in alphabetical order, which happened to be `bookworm`. CI therefore did not test the images behind `latest` and the bare version tags. Following `defaultDistro` tests what most users pull, and keeps doing so when the default changes. Testing a second distro was rejected because of the extra CI time.

## D-025: A failed image does not block the others

**Decision:** `Build`, `Test`, `Push-Digests` and `Publish-Manifests` process every image and fail only at the end, listing the failed ones. `Build` and `Test` record the status of each image in `generated/results-{arch}.json`. `Push-Digests` pushes only the images that were built and whose version passed the tests; without that record nothing is pushed. If the image of the default distro failed to build, `Test` uses another distro of the same version. `Publish-Manifests` skips an image unless there is a digest for every architecture listed in `assets.json`, so its tags keep the last published image. `publish.yaml` runs the later steps after a failure, and the run still ends as failed. `update-repo` runs only after a complete publish.

**Rationale:** The tasks used to stop at the first failed image. In December 2026 a single missing package on Noble (D-023) blocked three weekly publishes, so none of the other images received their base image updates. Requiring every architecture matters because `Publish-Manifests` used to accept a missing arm64 digest: publishing after an arm64-only failure would have replaced a multi-arch tag with an amd64-only one. Ending the run as failed keeps a partial publish visible. `publish-fork.yaml` is unchanged: it stops at the first failed step.

## D-026: Pinned workflow dependencies and a protected environment for Docker Hub

**Decision:** Workflows reference actions by commit SHA (with the version in a comment, updated by Dependabot) and install PowerShell modules with `-RequiredVersion`. The default workflow token is read-only. Every job that logs in to Docker Hub uses the `dockerhub` environment. `PSFirebird` is installed only by the jobs that build snapshots.

**Rationale:** Whatever runs in the publish jobs can replace the published images. A tag like `@v4` can be moved to another commit, and `Install-Module` without a version runs whatever was last published to the PowerShell Gallery. The environment allows the Docker Hub credentials to be restricted to `master`: as repository secrets, they are available to a workflow started from any branch. The workflow alone does not enforce this. A repository administrator must create the environment, restrict it to `master`, store `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` in it, and delete the repository secrets with the same names. Until then GitHub creates the environment without any protection and the repository secrets keep working.
