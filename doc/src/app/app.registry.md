# Registry

Registry browses `/cfg` in a tree with **Key**, **Type**, and **Value**
columns. Select a path to expand it or select a value to edit it inline.
On a path row, use the file icon to create a typed value or the folder
icon to create a child directory. **Cancel** discards the current edit. The registry subtree watch
refreshes expanded branches and clean values.

The **Key** column shows logical names. Select the type separately when
creating a value. The editor supplies the corresponding VFS suffix.

Integers use decimal text, booleans use `true` or `false`, and text uses
UTF-8. Raw bytes and floating-point keys use hexadecimal bytes in storage
order. Float keys preserve the IEEE 754 representation exactly. The
editor handles values up to 8 KiB.

Changes made through the VFS follow the registry's normal persistence
rules. Save checks the current value against the one shown when editing
began.
