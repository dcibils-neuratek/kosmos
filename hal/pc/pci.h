/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef HAL_PC_PCI_H
#define HAL_PC_PCI_H

#include <stdbool.h>
#include <stdint.h>

/*
 * Finding devices on a PC, which is the whole of what differs from the
 * other board.
 *
 * `virt` describes its devices in a device tree: thirty-two virtio windows
 * at a fixed address and a fixed stride, and a driver walks them by
 * arithmetic. A PC has no such list. Devices answer on a *bus*, and finding
 * one means asking every possible address whether anything is there - which
 * is what `pci_find` does, and why `hal/virtio/`'s drivers had to stop
 * naming slots before either board could share them.
 *
 * Configuration space is reached through two I/O ports, which is the oldest
 * mechanism and the one that needs nothing found first. There is a
 * memory-mapped alternative - ECAM, whose base is in an ACPI table - and it
 * is faster and reaches configuration space past the first 256 bytes.
 * Nothing here needs either, and finding ACPI is a table parser for a
 * device this can already talk to.
 */

struct pci_device {
    uint8_t  bus, slot, function;

    uint16_t vendor;
    uint16_t device;
    uint8_t  irq;               /* the legacy interrupt line, 0-15 */

    /*
     * The six base address registers, already decoded: the low bits that
     * say what kind of window it is are stripped, and a 64-bit memory BAR
     * has been folded into one entry with the next left zero. Zero means
     * "no window", which is what a BAR reads as when the device has fewer
     * than six.
     */
    uint64_t bar[6];
};

/* One 32-bit word of configuration space. `offset` is rounded down to four,
 * because that is the only width the port pair can address. */
uint32_t pci_config_read(uint8_t bus, uint8_t slot, uint8_t fn, uint8_t offset);
void     pci_config_write(uint8_t bus, uint8_t slot, uint8_t fn,
                          uint8_t offset, uint32_t value);

/*
 * The nth device with this vendor and device id, or false when there is no
 * such thing.
 *
 * `from` is where to start, so a caller wanting the second of something
 * passes the index after the first - which is how `virtio_open` finds a
 * keyboard and then a tablet behind one device id, exactly as the ARM board
 * scans on from a slot.
 *
 * A device id of 0xffff matches any, which is how a caller asks for "the
 * next virtio device of any kind".
 */
bool pci_find(uint16_t vendor, uint16_t device, unsigned from,
              struct pci_device *out, unsigned *found_at);

/*
 * The same, by what a device *is* rather than who made it.
 *
 * A sound controller has to be found this way: every chipset gives its own
 * the vendor's identifier, so QEMU's is 8086:2668 and a Comet Lake's is
 * something else, and matching on either would work on exactly one machine.
 * Class 4 subclass 3 is High Definition Audio wherever it is fitted.
 */
bool pci_find_class(uint8_t class, uint8_t subclass, unsigned from,
                    struct pci_device *out, unsigned *found_at);

/*
 * How many bytes the memory BAR at `index` decodes, or 0 when there is none.
 *
 * Asked the way the PCI specification describes: all ones written, and what
 * reads back says which address bits the device lets software set. **Memory
 * decoding is off while it happens**, because for as long as the BAR holds
 * all ones the device answers at an address that is somebody else's; the
 * command register and the BAR are both put back. A 64-bit BAR is sized
 * across both halves. `index` is the one `bar[]` uses.
 *
 * Needed because a driver in a process maps a window of a size, and the
 * address alone does not say how big it is: an xHCI controller's extended
 * capabilities can sit tens of kilobytes into its BAR.
 */
uint64_t pci_bar_size(const struct pci_device *dev, unsigned index);

/*
 * Turns on the two bits a driver needs before a BAR means anything: memory
 * space decoding, and bus mastering so the device may fetch its own
 * descriptors. Off out of reset, and a device with them off is one that
 * answers nothing and blames nobody.
 *
 * **And switches the device to MSI where it can**, which is why `dev` is
 * no longer const: `dev->irq` afterwards is the number the device will
 * actually interrupt on, and with MSI that is a vector this kernel chose
 * rather than a line the firmware assigned. A driver that copies `irq`
 * before calling this gets the wrong one.
 */
void pci_enable(struct pci_device *dev);

/*
 * **Only the interrupt**: an MSI where the device can take one, or MSI-X,
 * and the device counted as taken - its command register left as it is.
 * For a device the firmware already drives and Kosmos must not unsettle:
 * the integrated GPU, whose screen the firmware lit and whose I/O decoding
 * `pci_enable` would turn off (`docs/gpu3d.md` G7e). True, with `dev->irq`
 * the vector, when it has one; false leaves it on no interrupt at all.
 */
bool pci_take_interrupt(struct pci_device *dev);

/*
 * **Bus mastering on**, and nothing else in the command register: for a
 * device the firmware drives whose driver will have it fetch and write
 * memory - and whose MSI, a write by the device, needs it - but whose I/O
 * decoding `pci_enable` would turn off (the Mac Pro's GPUs, docs/amdgpu.md
 * V1). Linux's `pci_set_master`.
 */
void pci_set_master(struct pci_device *dev);

/* Bus mastering off. Read back, so the device has stopped when it returns. */
void pci_clear_master(struct pci_device *dev);

#endif /* HAL_PC_PCI_H */
