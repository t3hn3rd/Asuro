# driver.net.config

This unit reads typed network policy through the registry VFS. It
validates the selected interface path in `/cfg/asuro/net/interface.txt`
and opens files relative to that adapter. Adapter and protocol services
share these helpers without importing the hardware driver.
