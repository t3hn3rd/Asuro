# driver.video.doublebuffer

The double-buffer driver allocates a back buffer with `klalloc` and redirects drawing to it. Its `Flush` callback copies the full frame through `arch.platform.cpu.copyBytes`. Matching pitches allow one copy. A padded front buffer receives one copy per row so the padding remains intact.

Buffer addresses use `PtrUInt` and allocation sizes use `SizeUInt`. The driver registers as `BASIC_DOUBLE_BUFFER`.
