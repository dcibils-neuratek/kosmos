# Firmware

What a chip has to be sent before it will work, carried in the system's
image so a driver can send it on a machine with no network yet - which is
the machine a Wi-Fi dongle is plugged into (`docs/wifi.md` W1). A driver
reads one through `user/drivers/firmware.c`, by its path here, as
`firmware/rtlwifi/rtl8192fufw.bin`.

## rtlwifi/

Realtek's firmware for the two USB Wi-Fi chips `rtl8xxxu` drives here,
from linux-firmware, fetched from
<https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/rtlwifi/>
on 2 December 2026, unmodified:

    2ff74315287529dec2e50eb57d6e0c97d2116f28ae166773ccdf93b6360000c4  rtl8188eufw.bin   (version 28.0, RTL8188EUS)
    3001f8b50176ede76d0cde20c7c7ff84ebe12331049e65e1a1a768b1d45b74de  rtl8192fufw.bin   (version 7.3, RTL8192FU)

Linux-firmware's `WHENCE` gives both as "Redistributable. See
LICENCE.rtlwifi_firmware.txt", which is beside them, as linux-firmware
ships it in `LICENSES/`: redistribution in binary form, without
modification, with Realtek's notice reproduced. Updating one is replacing
the file and its sum here.

## intel/

Intel's Bluetooth firmware for the AX201 - the ThinkPad T14's - which
starts in a bootloader and is a controller only once this file is sent to
it (`docs/bluetooth.md` B3), from linux-firmware, fetched from
<https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/>
on 2 December 2026, unmodified:

    2e6a2027b9eeb3aa94255f10752bb828077739104b8be6769c7500322edddfd6  ibt-19-0-4.sfi
    fe272982577efdc289cfe3e8bedafca607c0b7d6c9df1aab1880e22ef930d077  ibt-19-0-4.ddc

`WHENCE` lists only this pair as a file for hardware variant 19 (0x13,
HrP); `ibt-19-0-0`, `-0-1`, `-0-3`, `-16-4`, `-32-0`, `-32-1`, `-32-4`,
`-240-1` and `-240-4` are links to it, and the stack follows the same
links (`bluetooth.c`). Its licence is "Redistributable. See
LICENCE.ibt_firmware", beside them as `LICENCE.ibt_firmware.txt`, from
linux-firmware's `LICENSES/`: binary redistribution, unmodified, with
Intel's notice reproduced and no reverse engineering.

## intel/iwlwifi/

Intel's Wi-Fi firmware for the AX201 on a Tiger Lake chipset - the T14's,
PCI `8086:a0f0`, a QuZ - which does the radio's 802.11 work once it is
loaded (`docs/wifi.md` W8), from linux-firmware, fetched from
<https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/iwlwifi/>
on 2 December 2026, unmodified:

    8f1b9bb98739a402d8414b7855b2c42256550ede329d06947d0f431f538dde77  iwlwifi-QuZ-a0-hr-b0-77.ucode

API 77, the one OpenBSD's `iwx` asks for (`IWX_QUZ_A_HR_B_FW`), version
77.1020930604.0. Its licence is "Redistributable. See
LICENCE.iwlwifi_firmware" (`WHENCE`), beside it as
`LICENCE.iwlwifi_firmware.txt`, from linux-firmware's `LICENSES/`: binary
redistribution, unmodified, with Intel's notice reproduced and no reverse
engineering. The other AX201s' and the AX200's files (`iwx_decode.c`'s
table) come when there is a machine with one.
