# The installed-image marker (#291)

How stormbootx knows that a disk already has the image it was offered, so that
it starts the disk instead of installing again. Two files, one format. An
installer that writes them gets this; an image without them is started as
before.

| File | Where | Who writes it |
|---|---|---|
| `\storm\installs` | the ESP of the **offered** image (an installer, such as Lite's ISO) | the image's build |
| `\storm\installed` | the ESP of the **installed** disk | the image's build with `image` as 64 zeros; the installer fills it in as its last step |

```text
schema = 1
name = lean
version = 0.1.0
image = <sha256 of the disk image that is installed, 64 lowercase hex>
```

At most 4096 bytes of text. Every key is required once, no other key is
allowed, and `#` starts a comment. `name` and `version` are 1 to 64 printable
ASCII characters.

## The check

After the claim and the attach, and before the image is published to the
firmware, stormbootx reads `\storm\installs` from the attached image. It then
reads `\storm\installed` from every local disk that is not removable, is not a
boot or release medium, and has a bootloader on its ESP.

| Case | What starts |
|---|---|
| A disk's `image` is the offered one | **that disk**, ahead of any other |
| No disk has it, or the disk has another image | the offered image |
| `image` is zeros: the installation did not finish | the offered image |
| Either file is missing or not as above | the offered image |
| The intent is `install` or `fresh`, or a command said `install` or `maint` | the offered image; nothing is compared |

- **The digest decides, not the version.** Lite's builds all carry one version,
  and another build of it has something new in it. `name` and `version` are for
  the console.
- **Older and newer are not told apart.** An offered image that is not the
  installed one is started.
- The disk's bootloader failing does not start the image: that would install
  over the disk without anybody asking.
- The claim has been made by then, so the engine has a clone for that boot.

The console and the panel say

```text
installed   : the image installs lean 0.1.0 (image 0123456789ab)
installed   : disk 1 (1862 GiB) has lean 0.1.0 (image 0123456789ab): the same
installed   : local disk sas MODEL SERIAL has lean 0.1.0, the same as the offered image: booting it
```

## What an image must have

- Its ESP in a GPT whose sectors are the size of the attached volume's blocks.
  A hybrid ISO has its GPT at 512 bytes, so it must be served with 512-byte
  blocks, as stormcentral's image boots do.
- `\storm\installs` only if starting it is meant to install. An ISO that is
  booted to be *run* on a machine which has the same image installed (a
  hardware round of the live system) starts the disk instead, unless the intent
  is `install` or the file is left out.

## StormCOS

A StormCOS release has neither file, so nothing here changes how it boots.
An installed StormCOS node boots its disk because the engine turns its intent
from `install` to `local` when the node reports the installation done
(stormblock#148). stormbootx never compared versions for it, and
the pallets cannot serve as a version: two releases can carry the same kernel
pallet and differ in everything else.

`\storm\installed` also counts where a pallet does (#191): of several local
disks that boot, one with an install of ours goes before a stale disk.
