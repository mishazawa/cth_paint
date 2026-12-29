# Headless Swift tests in the Linux cloud container

Research for [#5 Headless tests in the cloud](https://github.com/mishazawa/cth_paint/issues/5).
Tried on 2026-12-29 in the agent cloud container (Ubuntu 24.04, x86_64, 4 cores, 15 GB RAM).

## Answer

**Yes.** Agent sessions can build and run `swift test` for Foundation-only SwiftPM targets
(Swift 6 language mode, Swift Testing). download.swift.org is blocked, but the official
Docker Hub `swift` image is reachable through `registry-1.docker.io` and `auth.docker.io`,
which the allowlist permits. Its largest layer holds the unpacked toolchain. A short Python
script downloads that one layer over the registry HTTP API, with no Docker daemon, and unpacks
it into `/opt/swift`. Ubuntu packages cover the rest.

Measured:

| Step | Time |
|---|---|
| Toolchain layer download (1.15 GB compressed, `swift:6.4.4-noble`, amd64) | ~40 s |
| Full setup script (apt + download + streamed untar) | ~33 s |
| Clean `swift test` of the test package below (build + run) | ~6.5 s |
| Incremental `swift test`, nothing changed | ~1 s |

The unpacked toolchain takes 3.5 GB on disk.

Versions: `Swift version 6.4.4 (swift-6.4.4-RELEASE)`, `Target: x86_64-unknown-linux-gnu`,
Swift Testing `6.4.4`, swift-format `6.4.4`. These were the newest `-noble` tags on Docker Hub
when tested.

## What was tried

- **Ubuntu archive:** has no `swiftlang` package for 24.04 here (`apt-cache` finds nothing).
- **download.swift.org / swift.org:** rejected by the proxy (HTTP 403, host not allowed).
  This also rules out **swiftly**, because it downloads toolchains from download.swift.org.
- **Docker CLI:** installed, but no daemon is running (`/var/run/docker.sock` is missing), so
  `docker pull` cannot be used. It isn't needed: the registry is plain HTTPS.
- **Docker Hub registry API:** works. `auth.docker.io/token` gives an anonymous pull token, and
  `registry-1.docker.io/v2/library/swift/...` serves the tag list, manifests and blobs.
  The amd64 image `swift:6.4.4-noble` has 4 layers:
  `ubuntu:24.04` base (30 MB), apt dependencies (130 MB), toolchain (1.15 GB), and a 173-byte
  layer. The image config history shows that the toolchain layer is the official
  `swift-6.4.4-RELEASE-ubuntu24.04.tar.gz` from download.swift.org, checked against the Swift
  signing key at image build time and untarred into `/`. Its paths are `usr/...`, plus a few
  `var/` dpkg/log files from installing and removing curl, which we skip. The layer has no
  whiteout files. The image is built from [swiftlang/swift-docker](https://github.com/swiftlang/swift-docker).
- **ECR Public mirror** (`public.ecr.aws/docker/library/swift`): a possible fallback if Docker
  Hub rate-limits anonymous pulls. It returned HTTP 429 when tested, so it is **not verified**.

The toolchain is relocatable. It runs from `/opt/swift/usr/bin` or through a symlink in
`/usr/local/bin`, and finds its own libraries and `swift-build`/`swift-test`. The host is
Ubuntu 24.04 like the image's base, so the image's runtime libraries match. Before the apt
step, `libcurl4-openssl-dev`, `libxml2-dev` and `libz3-dev` were the only packages from the
image's dependency list that were missing. The script installs the full list from the image's
Dockerfile, so the result matches the image.

## Test package that passed

`Package.swift` (tools 6.0, `swiftLanguageModes: [.v6]`, `platforms: [.macOS(.v15)]`, which
has no effect on Linux), one library target `Packets`, one test target with a copied
`Fixtures/` resource:

- parse a 7-byte packet from `Data` (bit flags, little-endian `UInt16`);
- a parameterized `@Test(arguments:)`;
- load a JSON "sample recording" fixture through `Bundle.module` with `JSONDecoder` and
  `.iso8601` dates, then replay its packets;
- write and read a temp file with `FileManager.temporaryDirectory`, `UUID`, `JSONEncoder`.

All 4 tests passed (`✔ Test run with 4 tests in 0 suites passed`). After breaking one
expectation, `swift test` printed the failing `#expect` with its values and exited with
status 1, so an agent can use it as a pass/fail gate. Before the Swift Testing output,
`swift test` also prints an empty XCTest summary ("Executed 0 tests") on Linux. That is
normal and not a failure.

## Linux Foundation: what headless code must avoid

On Linux, `import Foundation` is swift-corelibs-foundation. Since Swift 6 it is built on the
shared [swift-foundation](https://github.com/swiftlang/swift-foundation) core
(`FoundationEssentials`, `FoundationInternationalization`), so `Data`, `Date`, `URL`,
`JSONEncoder`/`JSONDecoder`, `FormatStyle`, `UUID`, `FileManager` and `ProcessInfo` behave like
on macOS. Source: [swiftlang/swift-corelibs-foundation](https://github.com/swiftlang/swift-corelibs-foundation).

Checked with `swiftc -typecheck` of `import X`:

| Module | Linux |
|---|---|
| Foundation, FoundationEssentials, CoreFoundation, Dispatch | yes |
| Testing, XCTest | yes |
| Synchronization (`Mutex`, `Atomic`), Observation, RegexBuilder | yes |
| IOKit, CoreGraphics, os (`Logger`), Combine, simd, Accelerate | **no** |

Rules for the headless targets, so they build in the cloud:

1. Import only `Foundation` (or `FoundationEssentials`) and Swift standard modules. Keep
   IOKit/HID (the tablet reader, `tools/record.swift`), AppKit/SwiftUI, CoreGraphics and Metal
   in macOS-only targets that the headless targets do not depend on.
2. Do not use `os.Logger` or `Combine` in headless code. Put logging behind a small protocol,
   or use `print`/swift-log.
3. Do not use `simd`/Accelerate types in headless APIs. Use plain structs of `Float`/`Double`
   for points and pressure.
4. Load fixtures with `Bundle.module` and `resources: [.copy(...)]`, which works on Linux, and
   never with `Bundle.main` or absolute paths.
5. Avoid Objective-C runtime features: `@objc`, `NSObject` KVO, `NSKeyedArchiver`,
   `perform(_:)`. Linux has no ObjC runtime. Use `Codable` for storage.
6. A package that holds both macOS-only and headless targets must still *resolve* on Linux.
   Either keep macOS-only targets in the Xcode project or a separate package, or wrap their
   sources in `#if canImport(IOKit)`. `swift test` builds every target in the package by
   default; `swift test --filter` only filters which tests run.

## Candidate environment setup script (not applied)

Runs as root. It is idempotent: it skips the download if `/opt/swift` exists. It checks the
downloaded layer against its registry digest. Tested end to end in this container (~33 s).
To pin exactly, replace the tag with an index digest.

```bash
# Install the Swift toolchain from the Docker Hub official image (no docker daemon, no download.swift.org).
set -euo pipefail
SWIFT_TAG="${SWIFT_TAG:-6.4.4-noble}"
PREFIX="${PREFIX:-/opt/swift}"
if [ ! -x "$PREFIX/usr/bin/swift" ]; then
  DEBIAN_FRONTEND=noninteractive apt-get -q update || true
  DEBIAN_FRONTEND=noninteractive apt-get -q install -y binutils git libc6-dev libcurl4-openssl-dev \
    libedit2 libgcc-13-dev libpython3-dev libsqlite3-0 libstdc++-13-dev libxml2-dev libncurses-dev \
    libz3-dev pkg-config tzdata zlib1g-dev
  mkdir -p "$PREFIX"
  python3 -I - "$SWIFT_TAG" "$PREFIX" <<'PY'
import hashlib, json, subprocess, sys, urllib.request
tag, prefix = sys.argv[1], sys.argv[2]
repo = "library/swift"
tok = json.load(urllib.request.urlopen(
    f"https://auth.docker.io/token?service=registry.docker.io&scope=repository:{repo}:pull"))["token"]
base = f"https://registry-1.docker.io/v2/{repo}"
acc = ("application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,"
       "application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json")
def get(url):
    return urllib.request.urlopen(urllib.request.Request(
        url, headers={"Authorization": "Bearer " + tok, "Accept": acc}))
idx = json.load(get(f"{base}/manifests/{tag}"))
dig = next(m["digest"] for m in idx["manifests"]
           if m["platform"]["os"] == "linux" and m["platform"]["architecture"] == "amd64")
man = json.load(get(f"{base}/manifests/{dig}"))
layer = max(man["layers"], key=lambda l: l["size"])  # the layer that unpacks the toolchain tarball
h = hashlib.sha256()
tar = subprocess.Popen(["tar", "-xz", "-C", prefix, "usr"], stdin=subprocess.PIPE)
with get(f"{base}/blobs/{layer['digest']}") as r:
    while chunk := r.read(1 << 20):
        h.update(chunk); tar.stdin.write(chunk)
tar.stdin.close()
if tar.wait() != 0 or "sha256:" + h.hexdigest() != layer["digest"]:
    sys.exit("swift layer download or digest check failed")
PY
fi
ln -sf "$PREFIX/usr/bin/swift" /usr/local/bin/swift
"$PREFIX/usr/bin/swift" --version
```

Caveats:

- **Docker Hub anonymous pull limits** apply to the proxy's egress IP. Each setup run pulls one
  manifest and one blob. If Docker Hub returns 429, retry later or use the ECR Public mirror
  (unverified).
- **Trust:** the image is Docker's official `swift` image, built by the Swift project's
  swift-docker repo. That build checks the swift.org GPG signature, but we can't recheck it
  here: the `.sig` file lives on download.swift.org. The script checks only the registry
  digest.
- **Version bumps:** to move toolchains, change `SWIFT_TAG` (e.g. `6.4.4-noble`) and delete
  `/opt/swift`. The developer's Mac should use the same Swift minor version so that warnings
  and language-mode behaviour match.
- **Disk:** 3.5 GB unpacked. The download streams straight into `tar`, so there is no 1.1 GB
  tarball on disk.
- **apt:** during `apt-get update`, a connection to git.kernel.org was rejected (an extra apt
  source in the image). This doesn't matter: the needed packages come from the Ubuntu archive.
  The script tolerates a failing `update`.
- This was tested on x86_64 only. The script picks the `linux/amd64` manifest.
