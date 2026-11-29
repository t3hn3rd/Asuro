# driver.net.dev.e1000

Intel e1000 family Gigabit Ethernet NIC driver.

## Overview

This unit implements a driver for the Intel e1000 and compatible Gigabit Ethernet controllers. It initialises the NIC via MMIO, reads the MAC address from EEPROM, configures receive and transmit descriptor rings, and registers the device with `driver.net` as the active network interface.

The driver handles the following PCI device IDs (all vendor `$8086`):

| Device ID | Description |
|---|---|
| `$100E` | Intel 82540EM (e1000, common in QEMU) |
| `$153A` | Intel I217-LM |
| `$10EA` | Intel 82577LM |

## Dependencies

- `driver.net`
- `driver.net.types`
- `driver.bus.pci`
- `driver.types`
- `core.paging`
- `core.memory`
- `syslog`

## Constants

### MMIO Register Offsets
`E1000_REG_CTRL` (`$0000`), `E1000_REG_STATUS` (`$0008`), `E1000_REG_EEPROM` (`$0014`), `E1000_REG_IMASK` (`$00D0`), `E1000_REG_RCTRL` (`$0100`), `E1000_REG_RXDESCLO` (`$2800`), `E1000_REG_RXDESCHI` (`$2804`), `E1000_REG_RXDESCLEN` (`$2808`), `E1000_REG_RXDESCHEAD` (`$2810`), `E1000_REG_RXDESCTAIL` (`$2818`), `E1000_REG_TXDESCLO` (`$3800`), `E1000_REG_TXDESCHI` (`$3804`), `E1000_REG_TXDESCLEN` (`$3808`), `E1000_REG_TXDESCHEAD` (`$3810`), `E1000_REG_TXDESCTAIL` (`$3818`), `E1000_REG_TCTRL` (`$0400`).

### RCTL Bits
`E1000_RCTL_EN`, `E1000_RCTL_SBP`, `E1000_RCTL_UPE` (unicast promiscuous), `E1000_RCTL_MPE` (multicast promiscuous), `E1000_RCTL_LBM`, `E1000_RCTL_BAM` (broadcast accept), `E1000_RCTL_BSIZE_2048`, `E1000_RCTL_SECRC` (strip Ethernet CRC).

Receive setup enables unicast and multicast promiscuous reception, broadcast reception and storage of bad packets. I217 and 82577LM use transmit control `$3003F0FA` and inter-packet gap `$0060200A`. The generic E1000 keeps its default inter-packet gap. The harness checks the transmit register writes for all three models.

## Functions and Procedures

The E1000 unit registers its own boot callback at the `device` gate. The callback registers the three Intel PCI device IDs with the driver manager before PCI enumeration at `bus.late`.

### load
```pascal
function load(ptr: pointer): boolean;
```
Driver load callback. Maps the BAR0 MMIO region, resets the controller, reads the MAC address from EEPROM, configures the receive and transmit descriptor rings, enables the receiver, and calls `driver.net.registerNetworkCard` with the send callback and MAC address.

### send (internal callback)
Writes a frame into the next available transmit descriptor, updates the tail pointer, and waits for the transmit-complete status bit.

### recv (called from interrupt or polling)
Walks the receive descriptor ring, passes each completed frame to `driver.net.recv`, and replenishes the ring.

## Notes

- The EEPROM read procedure uses the EEPROM register's start/done bit protocol; a bitwise read loop is used for NICs without auto-read support.
- QEMU's default e1000 emulation (`$100E`) does not require an interrupt handler if the driver polls the receive tail pointer.

## Native DMA and validation

The x86-64 driver maps the adapter registers through the platform memory interface and routes interrupts through the selected platform implementation. DMA objects fit within aligned 4 KiB pages and retain their owning allocations. VirtualBox NAT validation obtained DHCP leases at 64 MiB and 6 GiB of guest RAM and received ping replies in the 6 GiB guest.

The `E1000` command prints the RX and TX descriptor ring bases as virtual
addresses, using the full pointer width of the running kernel.

For an I/O BAR, the driver selects the register at the base port and transfers its 32-bit value at base + 4. Interrupt exclusion protects each index/data pair. Without an EEPROM the driver reads the MAC from RAL0 and RAH0 through the same register interface. The shared test runner checks both operations with simulated ports.
