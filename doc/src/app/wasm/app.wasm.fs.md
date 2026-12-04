# app.wasm.fs

Registers Asuro's checked Preview 1 filesystem imports before Wasuro's defaults. Each VM has a guest descriptor table for standard I/O, the home preopen at fd 3, and open files. Asuro's process FD table owns the native handles.

The application home is exposed as `/`. This implementation accepts homes on directly mounted ext2 volumes under `/disk/` because ext2's VFS backend looks up components without following symbolic links. Guest paths used to open files are relative to the preopen. Parent traversal is denied, and the adapter uses existing VFS open, read, write, and close operations.

The initial imports cover preopen discovery, home directory enumeration, basic file open and create, read, write, seek, tell, stat, and close. Directory cookies refer to a snapshot captured on a read starting at cookie zero. Exclusive create, truncate, append, directory opens, and path mutation are pending. The VFS byte-count interface provides limited error information, so a zero-byte read before the reported end of a file or a zero-byte write is reported as an I/O error.
