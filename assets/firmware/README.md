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

Intel's files - the T14's AX201 for Wi-Fi and Bluetooth - are not here:
whether their licence lets them be carried is `release1.md` question 9.
