# tclwext4

Total Commander WFX file system plugin giving access from Windows to:

- **ext2/3/4** — read/write, on disks, USB sticks and images
- **SquashFS** — read-only, anywhere (gzip, xz, lz4 and zstd compression)
- **FAT12/16/32** — read/write, inside images only

Released builds are **read-only**; write support is available by building from
source. See Releases below.

Unmodified upstream libraries do the filesystem work:
[lwext4](https://github.com/gkostka/lwext4),
[squashfuse](https://github.com/vasi/squashfuse) and
[FatFs](http://elm-chan.org/fsw/ff/). All are vendored as submodules and none is
patched; an abstraction in `src/tcl_fs.c` puts them behind one API so the Total
Commander plumbing is written once.

---

# ⚠️ USE AT YOUR OWN RISK ⚠️

**This plugin writes to ext2/3/4 filesystems using an independent, partial
reimplementation of ext4 — not the Linux kernel driver. Using it can cause
unrecoverable data loss.**

**Do not point it at a filesystem whose contents you are not prepared to lose.
Work on a copy or an image. Run `e2fsck -f` under Linux after every write
session.**

---

## Why the risk is real

The read-only gate in this plugin blocks filesystems that *declare* features
lwext4 does not implement. That is necessary but not sufficient — it says
nothing about bugs in the features lwext4 does claim to support, and several of
those are load-bearing metadata paths.

**lwext4 is a subset implementation.** It targets embedded use and supports a
deliberately narrow feature set (see `EXT4_SUPPORTED_FINCOM` /
`EXT4_SUPPORTED_FRO_COM` in `ext4_types.h`). The kernel driver has two decades
of production exposure and a dedicated fsck; lwext4's write paths — extent tree
splitting, block group descriptor accounting, htree directory index updates —
are far less exercised. A wrong free-block count or a mis-split extent node is
not detected at write time; you find out later.

**Checksums make partial writes worse, not better.** `metadata_csum` is inside
lwext4's supported set, so this plugin will happily mount and write such a
filesystem. If lwext4 updates a structure but computes or places its checksum
differently from the kernel in some corner, the kernel later rejects that
metadata outright rather than tolerating it. Checksums turn a subtle
inconsistency into a hard mount failure.

**Journalling here is not the kernel's journalling.** lwext4 implements a jbd2
subset. This plugin calls `ext4_recover()` and `ext4_journal_start()`, and
refuses write access when `INCOMPAT_RECOVER` is set, but a crash, BSOD or a
yanked USB stick mid-transaction can still leave a state whose replay semantics
differ from what the kernel expects. The window is widened by write-back
caching, which is enabled for bulk copies (see `FsStatusInfoW`).

**Nothing here validates the filesystem first.** There is no fsck. A filesystem
that is already subtly damaged will be written to anyway, compounding the
damage.

**Concurrent access is unprotected.** MMP is not honoured — the plugin forces
read-only if the MMP feature bit is set, but MMP is rarely enabled. If the same
device is simultaneously visible to a VM, WSL2, or a hypervisor doing block
passthrough, two writers will destroy the filesystem and neither will notice.

**Raw disk writes bypass Windows' safety nets.** Writes go to
`\\.\PhysicalDriveN` at sector level. Windows does not arbitrate these against
its own volume cache for any other partition on the same disk, and removable
media can be pulled at any moment.

**FatFs is mature, but FAT is unforgiving.** FatFs itself is the most exercised
small FAT implementation there is, and the risk profile is genuinely lower than
lwext4's. What it lacks is any journalling at all — FAT has none to have. An
interrupted write leaves a half-updated FAT and directory entry with no replay
mechanism, and with `FF_VOLUMES` allowing several mounts at once, an abort can
leave more than one volume in that state. Cross-linked clusters and lost chains
are what `chkdsk` or `fsck.fat` exist to clean up afterwards.

**This plugin is new and lightly tested.** The scanner, the block device shim,
the path resolution and the symlink following are all recent code.

### Reducing the risk

- Use a read-only build unless you actually need to write. It cannot corrupt
  anything, and it is what the releases page ships.
- Prefer image files (`[add image...]`) over live devices; a corrupted image is
  a deleted file, not a lost disk. FAT is only ever touched inside images.
- Keep `readonly=1` in the ini unless you specifically need to write.
- Unmount cleanly: use `FsDisconnect` (TC's disconnect) rather than closing TC
  or pulling the stick, so caches flush and the journal stops.
- Run `e2fsck -f` (ext) or `fsck.fat -n` / `chkdsk` (FAT) after writing, before
  trusting the result.
- Never write to a filesystem that is mounted anywhere else at the same time.

---


## Configurations and packaging

Four solution configurations, each for Win32 and x64:

| Configuration | Writes? |
|---|---|
| `Debug`, `Release` | ext and FAT read/write; SquashFS read-only |
| `Debug_RO`, `Release_RO` | nothing writes, on any filesystem |

The read-only gate is **in the plugin, not in the libraries** — lwext4 and FatFs
are compiled identically in every configuration. `TCLWEXT4_READONLY` forces
`g_global_ro` on (not overridable from the ini, unlike the normal `readonly=1`)
and short-circuits every write entry point before it reaches a backend, so
there is one obvious choke point rather than a gate per filesystem. The version
resource carries `VS_FF_SPECIALBUILD` and a `SpecialBuild` string, so a
read-only DLL identifies itself in Explorer's Properties tab.

### Packaging

Building the solution also produces `build\dist\tclwext4[-readonly][-debug].zip`
containing both bitnesses, `pluginst.inf`, the licences and the README. Open it
in Total Commander and it offers to install the plugin.

`package.vcxproj` is what makes that work. A solution build runs MSBuild once
per platform and a `.sln` has no post-build step, so nothing in a normal build
ever sees `tclwext4.wfx` and `tclwext4.wfx64` together. The packaging project is
mapped in the solution to build under **x64 only** — an `ActiveCfg` line with no
matching `Build.0` for Win32 — and it depends on `tclwext4`, so the x64 plugin
already exists when it runs. It then builds the Win32 half and zips both.

**It builds that half by launching `msbuild.exe` as a separate process**, which
looks heavy-handed until you try the alternatives:

```xml
<Exec Command="&quot;$(MSBuildBinPath)\MSBuild.exe&quot; tclwext4.sln
               /t:tclwext4 /p:Configuration=$(Configuration) /p:Platform=Win32
               /nodeReuse:false" />
```

An in-process `<MSBuild>` task inherits the outer build's global properties, and
`CurrentSolutionConfigurationContents` — the solution's project-GUID-to-platform
map — is one of them. Three variations all failed on that:

1. `<MSBuild>` on `tclwext4.vcxproj` with `Platform=Win32`. The plugin compiled
   as Win32; its project references followed the inherited map to x64. `LNK4272`
   and 68 unresolved externals.
2. The same plus `RemoveProperties` to strip the map. Win32 then worked, but the
   x64 pass had nothing to map from and fell back to each library's *default*
   configuration — the first listed in its project file, `Debug|Win32`. Same
   error, opposite direction.
3. `<MSBuild>` on the `.sln`, so the solution would do the mapping itself. The
   inherited map still won over the one the inner solution would have computed.

A separate process starts with no inherited global properties, so the solution
computes its own map and the reference platforms come out right. `/nodeReuse:false`
stops a worker process outliving the build holding locks on the output
directory.

Every one of those failures reports as dozens of unresolved externals, with a
single `LNK4272` machine-type warning as the only real clue. If you change this,
that warning is the thing to look for.

Under CMake the read-only gate is the `TCLWEXT4_READONLY` option instead, and
there is no packaging step — the solution is the delivery path.

## Releases: read-only only

**Published releases are read-only builds. If you want write access, build it
yourself.**

A read-only build cannot corrupt anything: `TCLWEXT4_READONLY` forces every
volume read-only and short-circuits every write entry point before it reaches
lwext4 or FatFs. Browsing an ext4 root filesystem, pulling a config file out of
an ESP, or looking inside a SquashFS image are exactly the jobs most people
want, and none of them can go wrong. So those are shipped: grab
`tclwext4-readonly.zip` from the releases page, open it in Total Commander, and
it offers to install the plugin.

Write support is a different proposition. It writes raw sectors through partial
reimplementations of ext4 and FAT, with no fsck to catch the results — the
section above spells out why that is riskier than it sounds. A downloadable
read/write `.wfx` is something a person drops into their plugins directory and
points at a live disk without reading a word of this file. Requiring a Visual
Studio build is a crude filter, but it selects for people who have at least seen
the risks before their filesystem is at stake.

Building the read/write version is not a punishment, incidentally: clone, open
the solution, build. Every dependency is fetched automatically.

There is a second, smaller reason to prefer the read-only download: an unsigned
DLL that writes to `\\\\.\\PhysicalDriveN` is exactly the shape of thing you should
refuse to run from a stranger. A read-only build simply has less to be nervous
about, and no code-signing certificate changes that calculus for the writing
one.

### Telling them apart

A read-only build says so in three places, so you never have to guess which
`.wfx64` is sitting in your plugins directory:

- the version resource carries `VS_FF_SPECIALBUILD` and a `SpecialBuild`
  string, both visible in Explorer's Properties tab
- `FileDescription` ends with `(read-only build)`
- the startup line in the log reads `tclwext4 0.1.0 (64-bit) read-only build`

The first write attempt also explains itself once, rather than failing with a
generic error.

### What CI covers

`.github/workflows/build.yml` builds an 8-way matrix — `Debug`, `Release`,
`Debug_RO`, `Release_RO`, each for x64 and Win32 — plus a CMake job (normal and
`TCLWEXT4_READONLY=ON`) and a submodule-bootstrap job.

Two checks exist because the corresponding bugs are invisible otherwise:

- **The package ZIP** is verified on the x64 legs, where `package.vcxproj`
  builds: it must exist and contain `tclwext4.wfx`, `tclwext4.wfx64` and
  `pluginst.inf`. Cross-platform packaging has been broken three times by
  MSBuild property inheritance, each time surfacing as unresolved externals
  rather than anything that looks like a packaging problem.
- **The read-only marker** is checked on `_RO` legs by reading the built DLL's
  `FileDescription`. A read-only build that compiled without `TCLWEXT4_READONLY`
  would pass every other check in the workflow while silently shipping write
  support — which is the one failure that actually matters for a published
  release.

### CI artifacts are not releases

`.github/workflows/build.yml` builds both bitnesses on every push and pull
request and attaches the results as workflow artifacts. Those exist so a
contributor can confirm a change compiles. They expire after seven days, need a
GitHub login to download, are unsigned, and are named
`unsigned-ci-build-...` so nobody mistakes one for something to install. Treat
them as build logs that happen to contain a DLL.

The workflow also runs a `submodule bootstrap` job that checks out *without*
submodules on purpose, to prove the `FetchLwext4` and `FetchFatFs` targets still
work. That path once produced an empty static library rather than an
error, so it gets its own job instead of being assumed correct.

**Licensing plays no part in this.** Publishing the source is already
distribution, so the GPL obligations attach either way, and a binary sitting
next to complete corresponding source satisfies them cleanly. Read-only versus
read/write is a safety judgement, not a licence one, and anyone forking this is
free to ship read/write binaries under GPLv2 terms.

One trap when attaching source to a release: GitHub's auto-generated "Source
code (zip)" **omits submodule contents**, so `external/lwext4`,
`external/fatfs`, `external/squashfuse` and the decompressors all arrive empty
and the archive is not complete corresponding source. Attach an archive built
with `git-archive-all` or an equivalent instead.

## Build

There are six submodules — three filesystem readers and three decompressors:

| Path | Upstream | Provides |
|---|---|---|
| `external/lwext4` | [gkostka/lwext4](https://github.com/gkostka/lwext4) | ext2/3/4 |
| `external/fatfs` | [FatFs](http://elm-chan.org/fsw/ff/), via the [abbrev/fatfs](https://github.com/abbrev/fatfs) mirror | FAT12/16/32, exFAT |
| `external/squashfuse` | [vasi/squashfuse](https://github.com/vasi/squashfuse) | SquashFS 4.0 reader |
| `external/lz4` | [lz4/lz4](https://github.com/lz4/lz4) | lz4 decompression |
| `external/zstd` | [facebook/zstd](https://github.com/facebook/zstd) | zstd decompression |
| `external/xz-embedded` | [tukaani-project/xz-embedded](https://github.com/tukaani-project/xz-embedded) | xz decompression |

All six are pinned to an exact commit, so a clone built today and the same
clone built next year compile the same sources:

| Path | Pinned at |
|---|---|
| `external/lwext4` | `b2d8fe0` (2026-11-21) |
| `external/fatfs` | `R0.16` |
| `external/squashfuse` | `v0.5.1` |
| `external/lz4` | `v1.11.1` |
| `external/zstd` | `v1.6.0` |
| `external/xz-embedded` | `v2024-12-30` |

lwext4 is pinned to a commit rather than a tag because its only tag, `v1.0.0`,
is from 2016 and hundreds of commits behind; the pinned commit carries a run of
on-disk correctness fixes in the paths this plugin writes through. Everything
else is pinned to a release tag. `tools/pin-submodules.sh` is what established
this and can re-establish it; to move one dependency, bump it on its own and
commit the new gitlink, rather than re-running the script.

`git submodule update --init --recursive` runs automatically as a pre-build step
whenever any of them is missing, so a fresh clone builds without setup:
`FetchLwext4` in `lwext4.vcxproj`, `FetchFatFs` in `fatfs.vcxproj`, `FetchSqfs`
in `squashfuse.vcxproj` (which covers squashfuse, lz4 and zstd), and the
equivalent at configure time under CMake. All need `git` on PATH.

Each falls back to a direct `git clone` if the submodule update turns out to be
a no-op. That fallback now only matters when building from a source archive
rather than a clone, since an archive carries no index to hold gitlinks - and
note that it clones the default branch tip, so **a source-archive build is not
reproducible**. Clone the repository if that matters to you.

Open `tclwext4.sln` in Visual Studio 2022 and build Release for x64 and Win32,
or from a developer prompt:

```
msbuild tclwext4.sln /p:Configuration=Release /p:Platform=x64
msbuild tclwext4.sln /p:Configuration=Release /p:Platform=Win32
```

CMake is kept as an alternative (same defines, same outputs):

```
cmake --preset vs2022-x64 && cmake --build --preset x64-release
cmake --preset vs2022-x86 && cmake --build --preset x86-release
```

Produces `tclwext4.wfx64` and `tclwext4.wfx`. Put both in one directory and
point Total Commander at either; TC picks the matching bitness itself.

Every submodule is compiled into its own static library target rather than via
its upstream build files, and **no submodule is ever patched**. Each of the
three filesystem libraries needs configuring a different way, and the
differences are worth knowing before touching any of them:

| Library | How it is configured |
|---|---|
| lwext4 | `config/generated/ext4_config.h`, found through its `#ifndef`-guarded include hook, plus `config/ext4_types.h` shadowing the feature mask (see metadata_csum_seed) |
| FatFs | sources staged into `build/fatfs/` with our `config/ffconf.h` beside them |
| squashfuse | pre-generated `config/squashfuse/swap.*.inc`, plus `HAVE_*_H` defines for the codecs |

### lwext4 configuration

All of lwext4's build configuration lives in **`config/generated/ext4_config.h`**.
lwext4's own `include/ext4_config.h` begins with

```c
#if !CONFIG_USE_DEFAULT_CFG
#include "generated/ext4_config.h"
#endif
```

which is its documented hook for an external configuration. `config/` is on the
include path of the lwext4 and plugin projects, `CONFIG_USE_DEFAULT_CFG` is left
at 0, and
lwext4's `include/` has no `generated/` subdirectory of its own, so the include
resolves to ours unambiguously. Everything the header does not define keeps
upstream's default, since each knob in `ext4_config.h` is `#ifndef`-guarded.

Put configuration changes in that header, never in per-project preprocessor
definitions. The header is reached from the plugin sources too (via `ext4.h`),
so a single definition site is what guarantees the static library and the DLL
agree on struct layouts — a `CONFIG_EXT4_MAX_MP_NAME` that differed between them
would change `struct ext4_mountpoint` silently, with no link error and memory
corruption at runtime.

`lwext4.vcxproj` lists the lwext4 sources explicitly rather than globbing them.
MSBuild expands wildcards during project *evaluation*, before any target runs, so
on a fresh clone a glob would resolve to nothing and the pre-build fetch would
land too late to affect that same build. Re-sync the list against
`external/lwext4/src/*.c` on a submodule bump.

### FatFs configuration

FatFs cannot be configured the same way, and the difference forces a different
arrangement. Its knobs are plain `#define`s in `ffconf.h` with no `#ifndef`
guards, and `ff.h` pulls that file in with a quoted include — which MSVC
resolves against `ff.h`'s own directory before any `/I` path. So there is no way
to override it from the command line.

Instead, the build **stages FatFs into the build tree**: `ff.c`, `ff.h`,
`ffunicode.c`, `ffsystem.c` and `diskio.h` are copied to `build/fatfs/`, and
**`config/ffconf.h`** is dropped in beside them so the quoted include resolves
to ours. `external/fatfs` stays pristine. This is `StageFatFs` in
`fatfs.vcxproj` and `configure_file(... COPYONLY)` under CMake.

Settings changed from upstream, all of which matter:

| Setting | Value | Why |
|---|---|---|
| `FF_USE_LFN` | 3 | long filenames; an ESP is full of them |
| `FF_LFN_UNICODE` | 1 | UTF-16, matching the WFX W-API. **1 is UTF-16, 2 is UTF-8** — with 2, `ff.h` typedefs `TCHAR` as `char` and collides with `windows.h` |
| `FF_USE_CHMOD` | 1 | `f_chmod` / `f_utime`; without it they are compiled out and fail at *link* time |
| `FF_VOLUMES` | 10 | one slot per mountable FAT partition |
| `FF_MAX_SS` | 4096 | 4Kn images |
| `FF_LBA64` | 1 | images past 2 TiB |
| `FF_CODE_PAGE` | 437 | upstream default is 932 (Japanese) |
| `FF_FS_EXFAT` | 1 | occasionally used for large data partitions |

Two traps worth remembering. **`UNICODE` must be defined when compiling FatFs**
— `ff.h` includes `windows.h` itself on `_WIN32`, and without `UNICODE` that
gives `TCHAR` as `char` while FatFs uses `WCHAR`, so the two disagree. And
FatFs's defaults are minimal-footprint: **disabled functions vanish silently at
compile time**, so anything new in `tcl_fs.c` that calls an `f_*` function
deserves a glance at its `#if` guard before you find out from the linker.

### Shared-header hazard

The `CONFIG_*` list is duplicated in both lwext4 `.vcxproj` files and must stay
identical: these headers are shared, and a mismatch in e.g.
`CONFIG_EXT4_MAX_MP_NAME` silently changes struct layouts between the two.

## What gets found

`tcl_scan_all()` walks `\\.\PhysicalDrive0..63`. Partitions come from
`IOCTL_DISK_GET_DRIVE_LAYOUT_EX`, so Windows does MBR (including the EBR chain)
and GPT parsing. Partition **type codes are ignored** — every partition is
probed directly, and so is the whole device when there is no partition table
(mkfs straight onto a USB stick).

Probes run in order: **ext** superblock, then **SquashFS** magic, then **FAT**
BPB. FAT is attempted for image partitions only; the other two are attempted
everywhere. Each probe is logged, with the reason when a candidate is rejected.

Raw disk images added through `[add image...]` are parsed here instead: GPT
first, then MBR plus logical partitions, and if neither is present the whole
file is treated as one dd-style partition image.

## FAT support

Images containing both an ESP and a root filesystem — the usual UEFI layout —
show both partitions as separate volumes, so you can edit `grub.cfg` or drop in
a `.efi` binary without leaving the panel.

**FAT is recognised in images only.** On a physical disk Windows mounts FAT
itself and caches the same sectors, and nothing arbitrates between its cache and
ours; two writers with independent caches corrupt a filesystem quickly and
quietly. An image file has no second writer, so the hazard does not exist there.
`tcl_scan.c` enforces this: `tcl_probe_fat()` is only called for
`TCL_SRC_IMAGE` partitions. ext partitions are still found everywhere, since
Windows has no ext driver to conflict with.

Every partition considered during a scan is logged, with the reason when a
partition is rejected — sector size, cluster geometry, missing signature and so
on. If a FAT partition does not appear, that log line says which check failed.

Detection is deliberately strict — jump instruction, boot signature, power-of-two
cluster size, sane FAT and root-directory geometry, and a cluster count that
actually fits the partition. A loose check would claim partitions that merely
look plausible, and this plugin writes to what it claims.

### What differs from ext on FAT volumes

| | ext | FAT |
|---|---|---|
| Symlinks | followed | none exist |
| Permissions | mode bits | read-only attribute only |
| Timestamps | atime/mtime/ctime, UTC | one write stamp, local time, 2-second resolution |
| Feature gate | superblock flags | not applicable |
| Free space | superblock counters | `f_getfree` (walks the FAT on first call) |

FAT stores wall-clock local time with no timezone, so every conversion goes
through the local-time API. A timestamp written in one timezone reads back
differently in another — that is FAT's behaviour, not a bug here.

## SquashFS support

Read-only, which is not a limitation imposed here — SquashFS has no write path
at all. That makes it by far the safest of the three: no journal, no write-back
cache, no partial-update window, nothing to `fsck` afterwards. Every mutating
operation returns `EROFS` and the volume always mounts read-only.

**Allowed on physical disks as well as images**, unlike FAT. Windows has no
SquashFS driver, so there is no second writer to race with — and since the
plugin never writes, there would be nothing to race about regardless. A bare
`.squashfs` or `.sfs` file added through `[add image...]` works too, via the
same no-partition-table fallback that handles dd-style images.

**Compression: gzip, xz, lz4 and zstd.** SquashFS supports six codecs; this
build handles four. gzip needs no external library — squashfuse includes
`win/win_decompress.c.inc` unconditionally on `_WIN32`, implementing the gzip
decompressor over the bundled tinfl (`win/tinfl.c`). Linking real zlib as well
duplicates `sqfs_decompressor_zlib`, so `HAVE_ZLIB_H` must stay undefined. lz4,
zstd and xz come from submodules; zstd is built decoder-only, twelve files with
`ZSTD_DISABLE_ASM` so MSVC takes the C path instead of the GNU-as-only
`huf_decompress_amd64.S`.

### How xz support is wired in

xz is the one codec squashfuse cannot simply be handed a library for, because it
selects decompressors through a **static table in `decompress.c` with no
registration hook** — and the library it expects, liblzma, is 84 sources plus a
generated config header, which is a poor fit for a build that must work from a
clean clone in Visual Studio alone.

Instead the decoder is [XZ Embedded](https://github.com/tukaani-project/xz-embedded),
five files with no build system, configured through `config/xzemb/xz_config.h`
in the same way FatFs is configured through `config/ffconf.h`.

`config/xzemb/xz_config.h` is derived from the submodule's own
`userspace/xz_config.h`, and **the two are version-coupled: a bump must re-sync
them**. Upstream changed both halves together on 2026-11-20, replacing
`kmalloc(size, flags)` with `kmalloc_obj(type)` in both the decoder sources and
its userspace config. An unpinned tree picked up the new sources against this
old config and failed to link with `unresolved external symbol kmalloc_obj`,
referenced from `xz_dec_stream.obj`, `xz_dec_lzma2.obj` and `xz_dec_bcj.obj` -
a link error rather than a compile error, because an undefined `kmalloc_obj`
parses as an implicit function declaration.

`config/xzemb/xz_config.h` now defines **both** names, so it builds against
either generation and a bump cannot reintroduce that link error - whichever the
sources call is defined, and the other is an unused macro. Note `kmalloc_obj`
takes a dereferenced object rather than a type: `kmalloc_obj(*s)` expands to
`malloc(sizeof(*s))`. Verified by compiling all five sources at both
`v2024-12-30` and `52f2742` against this header, with no undefined allocator
symbols left in either. Its API is
nothing like liblzma's, so about sixty lines of glue live in
**`config/squashfuse/win_decompress.c.inc`**, which shadows squashfuse's file of
the same name and adds `sqfs_decompressor_xz` alongside the gzip one.

The shadow works because `decompress.c` writes `#include "win_decompress.c.inc"`
*without* a `win/` prefix, so the quoted include misses the submodule's own
directory and falls through to the include path — where `config/squashfuse`
is listed first. Our copy pulls in the original explicitly.

**This is the most fragile arrangement in the project.** If upstream ever adds
the `win/` prefix, the shadow is silently bypassed and xz support disappears
with no build error. The symptom is an xz image failing to mount with
"unsupported compression" after the scan advertised xz as supported;
`tcl_sqfs_mount()` logs a pointer to this arrangement when it sees exactly that
combination. Read the comment at the top of the file before bumping squashfuse.

`XZ_DEC_SINGLE` is used because squashfuse hands over a whole compressed block
and a whole output buffer at once, and BCJ filters (`XZ_DEC_X86` and the ARM
variants) are built in because `mksquashfs -Xbcj x86` is common on appliance
images — a stream using a filter that was not built fails to decode rather than
degrading.

Still missing is **lzo**, which would be easy (`minilzo.c` is a single file
exporting exactly the `lzo1x_decompress_safe` that squashfuse calls, plus a
three-line shim header so `<lzo/lzo1x.h>` resolves) but is rare enough in
practice not to have been worth adding.

Otherwise squashfuse needed no porting work: it ships `win/win32.h` with
`typedef HANDLE sqfs_fd_t`, and `sqfs_init(fs, fd, offset)` takes a byte offset,
which is exactly what `tcl_bdev` holds for a partition.

## Read-only policy

SquashFS volumes are always read-only — the format has no write path, so this is
not a restriction imposed here. For ext and FAT, the plugin drops a volume to
read-only, rather than risking corruption, when any of these hold:

| Condition | Why |
|---|---|
| the volume is SquashFS | read-only by format |
| `ro_compat` bits outside `EXT4_SUPPORTED_FRO_COM` | lwext4 would ignore semantics it does not implement |
| `INCOMPAT_RECOVER` set | lwext4 lists this as *ignored* and will mount over an unreplayed journal |
| `INCOMPAT_MMP` set | multi-mount protection cannot be honoured |
| `s_state` dirty **and no journal** | nothing could have replayed, so inconsistencies may be real |
| `s_state` has `EXT4_ERROR_FS` | errors were recorded and no `e2fsck` has run since |
| `metadata_csum_seed` whose seed no longer matches the UUID | see below |
| the media turns out to be write protected | discovered at the first write, not at open |
| physical drive, process not elevated | raw disk writes need admin |
| `readonly=1` in the ini | user override |

`incompat` bits outside `EXT4_SUPPORTED_FINCOM` are not read-only-able —
those volumes are listed but refuse to mount at all.

**Write-protected media is only discovered at the first write.** Windows lets a
write-protected device be opened with `GENERIC_WRITE` and refuses with
`ERROR_WRITE_PROTECT` when you actually write, so it cannot be detected when the
volume is opened. It matters at mount, because mounting read-write *writes*:
lwext4 updates the superblock with the mount count, mount time and not-clean
flag, exactly as the kernel does. A failed read-write mount therefore tears down
and retries read-only rather than giving up, and the volume appears with
`media-write-protected` as its reason. Locked SD-card adapters and sticks with a
physical switch land here.

### metadata_csum_seed

e2fsprogs 1.47 turned `metadata_csum_seed` (incompat `0x2000`) on by default, so
essentially every ext4 filesystem created by a current distribution carries it.
lwext4 does not know the bit and refuses to mount, which would leave this plugin
unable to open newly-created filesystems at all. `config/ext4_types.h` shadows
lwext4's header to add the bit to `EXT4_SUPPORTED_FINCOM`.

That is safe because the feature changes nothing on disk. It only says "take the
checksum seed from `s_checksum_seed` rather than deriving it from the UUID", and
exists so `tune2fs -U` can change the UUID without rewriting every checksum.
`mke2fs` sets `s_checksum_seed = crc32c(~0, uuid)` at creation, and lwext4
always derives from the UUID - in `ext4_balloc.c`, `ext4_dir.c`,
`ext4_dir_idx.c`, `ext4_extent.c`, `ext4_fs.c`, `ext4_ialloc.c`,
`ext4_journal.c` and `ext4_xattr.c`, all through
`ext4_crc32c(EXT4_CRC32_INIT, sb->uuid, sizeof(sb->uuid))`. While the two agree,
every checksum lwext4 reads and writes is bit-identical to the kernel's.

Once they diverge - which only happens after the UUID is changed - all of them
are wrong: reads fail verification and writes would put bad checksums on disk.
So `tcl_probe_ext()` compares `s_checksum_seed` against the derived value and
forces the volume read-only when they differ, with
`csum-seed-differs-from-uuid` as the reason. Read-only is sufficient there, since
lwext4 guards both of its `ext4_sb_write()` calls on `!fs->read_only` and
`tcl_bdev` refuses writes to a read-only handle.

Widening the mask without that check would not be safe, and the two belong
together.

**A dirty `s_state` alone does not force read-only.** For a journalled
filesystem the kernel clears `s_state` on mount and restores it on clean
unmount, while `INCOMPAT_RECOVER` is set only when the journal actually holds
entries to replay. "Dirty, no `RECOVER`" therefore means mounted-but-nothing-
pending, which the kernel mounts read-write without comment — and it is a state
USB sticks reach routinely after an ordinary unmount. Earlier versions refused
writes here, which was too strict; `RECOVER` is checked separately and still
does force read-only.

`EXT4_ERROR_FS` is treated the opposite way: something already went wrong and
nobody has run `e2fsck`, so writing more is how a recoverable problem becomes an
unrecoverable one.

Every scan now logs the raw `s_state`, `compat`, `incompat` and `ro_compat`
words, so an unexpected read-only decision can be checked against
`dumpe2fs -h` rather than guessed at.

**Note on `orphan_file`:** `mkfs.ext4` from e2fsprogs 1.47 enables `orphan_file`,
but that is `COMPAT_ORPHAN_FILE` — a *compat* bit, so it does not affect this gate
and such filesystems mount read-write fine. The separate `RO_COMPAT_ORPHAN_PRESENT`
bit is set by the kernel only while the fs is writeably mounted and cleared on clean
unmount, so seeing it means the volume was not cleanly unmounted and the orphan file
may hold inodes still pending deletion or truncation. Do **not** clear it to force
read-write; run `e2fsck -f` on Linux, which processes the orphans and clears the bit.

## Custom columns

The plugin also implements TC's content interface, so volume state is visible in
the panel rather than only in the log. In Total Commander: *Configuration >
Options > Display > Custom columns*, or Ctrl+F1/F2 on a custom view, then pick
fields from the `tclwext4` plugin.

| Field | Notes |
|---|---|
| Status | `rw`, `ro`, `unsupported: incompat 0x…`, or `… (not mounted)` |
| Read-only why | superblock reason, or `not elevated` / `device opened read-only` |
| Volume label | `s_volume_name` from the superblock |
| UUID | `s_uuid` |
| Block size | filesystem block size |
| Size | partition size in bytes |
| Free | requires a mount; returns `ft_delayed` under `CONTENT_DELAYIFSLOW` |
| Features | raw `compat` / `incompat` / `ro_compat` words |
| Backing store | `\\.\PhysicalDriveN` or image path |

Volume fields are populated for root-level entries only; the Unix fields only
for rows inside a volume.

Three things worth knowing about the Unix fields:

- **FAT reports `n/a`**, not blank. FAT has no Unix metadata at all, and an
  empty cell would read as "not known yet" — a different claim.
- **They cost an inode read per row**, so under `CONTENT_DELAYIFSLOW` they
  return `ft_delayed` and TC fetches them on its background thread. The panel
  stays responsive and the cells fill in.
- **Symlinks report their own metadata, not the target's.** Path resolution
  follows symlinks everywhere else in the plugin, so these two fields use
  deliberately non-following lookups (`ext_path_raw`,
  `tcl_sqfs_lookup_nofollow`). Otherwise a symlink row would show the target's
  permissions and an empty link target.

uid and gid are numeric. Resolving them to names would mean parsing
`/etc/passwd` inside the volume, which is right for a root filesystem image and
wrong for anything else, so it is not done.

On SquashFS, uid/gid are stored as indices into a shared id table rather than as
values, and are resolved through `sqfs_id_get()` — reading the inode fields
directly would yield plausible but wrong small integers.

## Volumes: unmounting, identifying, inspecting

Total Commander offers WFX plugins no API for custom context-menu items or
tooltips, so these hang off the hooks that do exist:

**Managing images.** Images are remembered in the ini between sessions, so
"forget this image" is what you usually want rather than a bare unmount — an
unmounted image is simply mounted again on next access.

- `[manage images...]` opens a dialog listing every remembered image, with
  **Remove selected** and **Remove all** buttons. It also shows where the
  settings file lives.
- `[unmount all images]` unmounts and forgets all of them after a confirmation.
  Physical partitions are never touched by either.
- Alt+Enter (or right-click > Properties) on an image shows its details and then
  opens the manage dialog with that image preselected.
- Alt+Enter on a physical partition offers a plain unmount.

Removal is deliberately **not** wired to the Delete key or the context menu's
Delete entry. TC deletes a directory by recursing through the plugin and
deleting its *contents* first, then calling `FsRemoveDir` — so mapping that to
"remove image from list" would erase the filesystem before the plugin ever heard
about it.

**Telling images from partitions.** Images show the shell icon for their file
type; physical partitions keep the default folder icon. This avoids shipping an
icon resource and avoids `shell32.dll` icon indices, which move between Windows
versions. The `Type` custom column says `image` or `partition` outright.

**Seeing an image's path.** There is no tooltip API. The `Backing store` custom
column carries the full path, and TC can show content-plugin fields in its
custom file tips as well as in columns — configure it there if you want it on
hover. The properties dialog also shows it.

## Ini

Total Commander tells the plugin where to store its settings through
`FsSetDefaultParams`; the plugin does not choose the location. In a default
install that is `wincmd.ini`'s directory — typically
`%APPDATA%\GHISLER\` — but a portable install or a `wincmd.ini` moved via the
`-i` switch or the `CMDINI` environment variable puts it elsewhere.

To see the actual path: it is written to TC's log at startup, and shown at the
top of the `[manage images...]` dialog.

Settings live under `[tclwext4]`:

```
readonly=0
debuglog=0
image1=D:\sd.img
image2=D:\rootfs.ext4
```

`readonly=1` forces every writable volume read-only. `debuglog=1` sends the
kept log lines to `OutputDebugString` in a Release build; see Diagnostics.

## Symlinks

Symlinks are followed. `tcl_realpath()` resolves every path component, not just
the last, so a directory reached through a symlinked parent is enterable.
Resolution is depth-capped at `TCL_SYMLINK_MAX` (8), so loops terminate; a
broken or looping link falls back to the unresolved path, which surfaces as a
normal "not found" from lwext4 rather than a silent wrong target. Rows still
carry `FILE_ATTRIBUTE_REPARSE_POINT` so the panel can tell them apart.

Absolute targets are re-rooted at the volume's mount point, so `/usr/lib` inside
the volume means the volume's own `/usr/lib`, never a host path. Targets that
point outside the filesystem cannot be represented and resolve to nothing.

## Attributes and timestamps

TC's *Files > Change attributes* works, with two mappings that are lossy by
nature:

- **Creation time is ignored.** ext4's `ctime` is the inode *change* time, not a
  creation time, and POSIX offers no way to set it. ext4 does store a real birth
  time in the 256-byte inode's extra fields, but lwext4 exposes no accessor for
  it. Setting access and modification time works.
- **Only the read-only bit maps to ext4.** It clears or restores write bits in
  the mode. Hidden, system and archive have no equivalent and are ignored rather
  than being invented as extended attributes. Clearing read-only restores the
  owner write bit only — the original group and other bits are gone once
  cleared, so use `chmod` under Linux if the exact mode matters.

Timestamps follow symlinks (`utimes()` semantics, not `lutimes()`), because path
resolution follows them everywhere.

Symlinks are followed on SquashFS as well as ext, at every path component. One
difference in the implementation: SquashFS directories carry no `.` or `..`
entries, so a relative target such as `../lib/libfoo.so` cannot be walked by
lookup and is folded into the path lexically first. Targets that would escape
above the image root are clamped to it, and absolute targets are re-rooted at
the image, never at a host path.

## Diagnostics

Logging has two levels.

**Kept in Release** — one line per volume found, per mount, and per read-only
decision, plus the version and settings path at startup. These are the lines the
sections above point you at when a volume mounts read-only or a partition is not
recognised. They reach:

- Total Commander's plugin log whenever TC supplies a `LogProc`. That needs a
  log file configured under *Configuration > Options > FTP*, and whether
  `msgtype_details` reaches it varies between TC versions.
- `OutputDebugString`, in Debug builds always, and in Release only when
  `debuglog=1` is set in the ini — so a volume can still be diagnosed in the
  field without swapping in a debug build.

**Compiled out in Release** — per-entry chatter: symlink resolution, per-check
scan rejections, FAT BPB field failures. `tcl_dbgf()` is a macro expanding to
nothing unless `_DEBUG` or `TCLWEXT4_VERBOSE` is defined, so a shipped plugin
never emits a line per directory entry.

Capture either with
[DebugView](https://learn.microsoft.com/sysinternals/downloads/debugview),
filtered on `tclwext4`. Run DebugView elevated if Total Commander is elevated,
or it will not see the process. `OutputDebugString` also works during the
startup scan, before TC has supplied a log callback.

## Unbuffered I/O and buffer alignment

Physical drives are opened with `FILE_FLAG_NO_BUFFERING | FILE_FLAG_WRITE_THROUGH`
so that reads are not served from a stale Windows cache and writes reach
removable media promptly. That flag carries a requirement that is easy to miss:
**the caller's buffer must be sector-aligned in memory**, not just the file
offset and transfer length.

lwext4, FatFs and squashfuse all allocate their cache buffers from their own
allocators with no such guarantee, so `tcl_bdev` checks the address and bounces
through a page-aligned scratch buffer when needed. Without that, the first
cached read at mount time fails with `ERROR_INVALID_PARAMETER` and surfaces as
`ext4_mount()` returning `EIO` — a mount failure with nothing pointing at
alignment.

Images are opened buffered and have no alignment constraint, which is why this
only ever affected physical disks. The scanner never hit it either: its buffers
come from `VirtualAlloc` and are page-aligned by construction.

## When a physical disk refuses writes

On some systems a USB disk that is demonstrably writable by other tools still
refuses writes issued by this plugin, returning `ERROR_WRITE_PROTECT` (19) on
the first write — which for ext is lwext4's superblock update at mount time.

The plugin handles this gracefully: `IOCTL_DISK_IS_WRITABLE` is checked before
opening for write, a refused write downgrades the volume to read-only rather
than failing the mount, and the result is remembered so later mounts do not
retry. The volume appears with `media-write-protected` and browsing and copying
out work normally.

What has been eliminated, on a machine where this happens:

| Tried | Result |
|---|---|
| Elevation | already elevated; the scan reads the disk fine |
| Disk `READONLY` attribute | not set (`diskpart` → `attributes disk`) |
| Mounted volumes needing `FSCTL_LOCK_VOLUME` | the disk has no volumes at all |
| Exclusive handle (share mode 0) | no effect; reverted, since it blocks imaging tools |
| Buffered instead of direct I/O (`nobuffering=0`) | no effect |
| Whether the caller is signed | Rufus, `diskpart` and Total Commander all are |
| Whether the region matters | `diskpart clean` writes sector 0; HxD writes inside the partition |

So it is not the process, the region, the handle flags or any Windows
arbitration rule that has been identified. Something in that environment treats
this caller differently in a way the API surface does not expose. If you hit it,
the practical route is to work on an image file — images are ordinary files and
entirely unaffected — and write it to the device with an imaging tool.

`nobuffering=0` in the ini switches physical disks to buffered I/O. It is left
in as a diagnostic; direct I/O remains the default because it avoids serving
reads from a stale Windows cache on removable media.

## Known limits

- Cross-volume rename returns `FS_FILE_NOTSUPPORTED`; TC falls back to
  copy+delete. This also covers moving between the ext and FAT partitions of one
  image, since those are separate volumes.
- Resume is not supported for either direction.
- lwext4 is not thread-safe; all calls are serialised through one critical
  section, so parallel panel operations do not overlap. FatFs and squashfuse go
  through the same lock.
- Write-back caching (ext only) is enabled for multi-file operations and flushed
  at the end of each file, so an abort costs at most the file in flight.
- SquashFS is read-only, gzip/xz/lz4/zstd only (no lzo), and version 4.0 only.
- FAT is not offered on physical disks, deliberately — see FAT support.
- No extension association: the plugin is reachable through Network
  Neighborhood or an explicit `cd`, because extension association belongs to
  TC's packer (WCX) interface, not the file system (WFX) one.

## Versioning

`src/version.h` is the single source of truth. It feeds `src/tclwext4.rc`
(so Explorer's Properties tab and Total Commander's plugin list show a real
version), the line written to TC's log at startup, and the caption of the
manage-images dialog — so those can never disagree.

`OriginalFilename` differs per bitness. Both build systems define
`TCLWEXT4_WFX64` for 64-bit builds rather than relying on `_WIN64`, which
`rc.exe` is not guaranteed to have defined.

The resource carries `VS_FF_PRERELEASE`, and `VS_FF_DEBUG` in Debug builds.
Drop the prerelease flag when the plugin stops being one.

## License

**tclwext4 is GPL-2.0-or-later.** Not by preference — lwext4 is mixed-licensed,
and two of the files this plugin links (`ext4_extent.c`, `ext4_xattr.c`) are
GPL-2.0-or-later while the rest is BSD-3-Clause. `ext4_extent.c` cannot be
dropped: extents are how every modern ext4 filesystem stores its block map.

FatFs is BSD-1-Clause and adds no obligation of its own; it was chosen over
fat_io_lib partly for that reason. Only its copyright notice must be retained.

The obligation attaches on **distribution**, not on use. Internal use triggers
nothing; shipping a binary means shipping complete corresponding source for the
whole plugin.

See [THIRD-PARTY-LICENSES.md](THIRD-PARTY-LICENSES.md) for the per-file
breakdown, the note on `src/wfxplugin.h` not being an SDK copy, and the
unresolved question of a GPL plugin loaded into proprietary Total Commander.
That question is one for counsel, not for this README.
