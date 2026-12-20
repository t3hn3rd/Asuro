# driver.storage.fs.clipboard

Registers a system-wide volatile clipboard at `/dev/clipboard` using the VFS device-node interface. The clipboard is initially empty and is shared by all processes and all open handles.

Open the endpoint for writing and write the complete payload at offset zero to replace the current contents. Each successful write stores exactly one payload of up to 64 KiB. Larger writes and writes at nonzero offsets return zero without changing the clipboard. A zero-length write at offset zero with a valid buffer clears it. Opening or closing a handle does not change its contents.

Open for reading and read from offset zero to retrieve the most recent payload. Reads support byte offsets and do not consume the contents. The file size reports the current payload length. Applications requiring a consistent complete value can read up to the 64 KiB maximum in one operation. The clipboard stores arbitrary bytes and dynamically allocates only the current payload, releasing the previous allocation after replacement.

Terminal uses this endpoint for mouse-driven copy and paste. Other applications can use the same endpoint through ordinary VFS operations.
