/* SPDX-License-Identifier: GPL-2.0-or-later */
/*
 * config/ext4_types.h
 *
 * Shadows lwext4's own ext4_types.h to add metadata_csum_seed to the supported
 * incompat mask, without patching the submodule.
 *
 * WHY THIS EXISTS
 *
 * e2fsprogs 1.47 turned metadata_csum_seed on by default, so essentially every
 * ext4 filesystem created since then carries incompat bit 0x2000. lwext4 does
 * not know the bit and refuses to mount - which would mean this plugin cannot
 * open a filesystem made by any current distribution. That is too large a hole
 * to leave open, hence this shadow.
 *
 * WHY IT IS SAFE
 *
 * The feature changes nothing on disk. It only says "take the metadata checksum
 * seed from s_checksum_seed instead of deriving it from the UUID", and it exists
 * solely so tune2fs -U can change the UUID without rewriting every checksum in
 * the filesystem.
 *
 * mke2fs sets s_checksum_seed = crc32c(~0, uuid) when it creates the
 * filesystem, so the stored seed and the derived one are identical until
 * somebody changes the UUID. lwext4 always derives from the UUID - in
 * ext4_balloc.c, ext4_dir.c, ext4_dir_idx.c, ext4_extent.c, ext4_fs.c,
 * ext4_ialloc.c, ext4_journal.c and ext4_xattr.c, all via
 * ext4_crc32c(EXT4_CRC32_INIT, sb->uuid, sizeof(sb->uuid)) - so while the two
 * agree, every checksum lwext4 reads and writes is bit-identical to the
 * kernel's.
 *
 * When they do NOT agree, every one of those is wrong: reads fail verification
 * and writes would put bad checksums on disk. So tcl_probe_ext() compares the
 * two and forces the volume read-only when they differ. Widening the mask here
 * without that check would be unsafe.
 *
 * HOW THE SHADOW WORKS
 *
 * lwext4 includes this header as <ext4_types.h>, and config/ precedes
 * external/lwext4/include on the include path, so this file wins. It pulls in
 * the real one by relative path, then redefines the mask. CONFIG_SUPPORTED_FINCOM
 * (in ext4_config.h) expands EXT4_SUPPORTED_FINCOM at its use site, so both
 * lwext4's internal ext4_fs_check_features() and the plugin's own scanner pick
 * up the new value from this one edit.
 *
 * ON BUMPING THE SUBMODULE
 *
 * Re-check that EXT4_SUPPORTED_FINCOM below still matches upstream's, and that
 * upstream has not meanwhile added csum_seed support of its own - at which
 * point this file should be deleted rather than merged.
 */
#ifndef TCLWEXT4_EXT4_TYPES_SHADOW_H_
#define TCLWEXT4_EXT4_TYPES_SHADOW_H_

#include "../external/lwext4/include/ext4_types.h"

/* Not defined by lwext4, since it does not know the feature. */
#ifndef EXT4_FINCOM_CSUM_SEED
#define EXT4_FINCOM_CSUM_SEED 0x2000
#endif

/*
 * Upstream's definition plus CSUM_SEED. Keep the first five in step with
 * external/lwext4/include/ext4_types.h.
 */
#undef EXT4_SUPPORTED_FINCOM
#define EXT4_SUPPORTED_FINCOM                                                  \
	(EXT4_FINCOM_FILETYPE | EXT4_FINCOM_META_BG |                          \
	 EXT4_FINCOM_EXTENTS | EXT4_FINCOM_FLEX_BG |                           \
	 EXT4_FINCOM_64BIT | EXT4_FINCOM_CSUM_SEED)

#endif /* TCLWEXT4_EXT4_TYPES_SHADOW_H_ */
