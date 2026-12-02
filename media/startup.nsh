@echo -off
# stormbootx: start the boot agent from an EFI Shell fallback (#60).
#
# Firmware with no boot option for this media drops to its built-in shell,
# which runs startup.nsh. Find the stormbootx media whatever fsN it is and
# start its BOOTX64.EFI. stormboot.conf is the mark: a local disk's ESP has a
# BOOTX64.EFI too (stormuefi on an installed disk, a stale Windows), never
# this file. Kept to what the EDK shell 2.31 (EFI 1.10) and Shell 2.x both
# take: for/endfor, nested if exist/endif and goto.
#
# One medium only (#180): after stormbootx returns, jump out of the loop
# rather than start another medium. The old guard was a shell environment
# variable; server8's AMI shell kept it across a reset and skipped every medium.
# A goto out of the loop needs no variable and works even on an old stick whose
# firmware still holds stormbootx_started=yes (#263). The old EDK Shell accepts
# goto but rejects `exit /b` (seen in the two-media OVMF boot).
for %i in fs0 fs1 fs2 fs3 fs4 fs5 fs6 fs7
  if not exist %i:\stormboot\stormboot.conf then
    if exist %i:\ then
      echo startup.nsh: %i: no \stormboot\stormboot.conf: not stormbootx media
    endif
  endif
  if exist %i:\stormboot\stormboot.conf then
    if exist %i:\EFI\BOOT\BOOTX64.EFI then
      echo startup.nsh: starting stormbootx from %i:
      %i:
      \EFI\BOOT\BOOTX64.EFI
      echo startup.nsh: stormbootx on %i: returned to the shell
      goto done
    endif
    if not exist %i:\EFI\BOOT\BOOTX64.EFI then
      echo startup.nsh: %i: \stormboot\stormboot.conf but no \EFI\BOOT\BOOTX64.EFI
    endif
  endif
endfor
echo startup.nsh: back at the shell: no stormbootx media on fs0..fs7
:done
