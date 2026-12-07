# Files

The breadcrumb bar scrolls horizontally when a path is wider than the toolbar. Navigation brings the current directory into view. Drag the bar to reach earlier folders, then click a folder to navigate there. Long names appear with an ellipsis and still open the full path. Click the current folder or the background of the bar to edit the complete path. Enter navigates and Escape returns to the breadcrumbs.

Use **+** in the Bookmarks sidebar to pin the current directory. Long-press a bookmark to remove it. Files supports up to 16 pins and shares their order across open Files windows. The initial pins are `/`, `/sys`, and `/boot`. Removing them all leaves the sidebar empty the next time Files opens.

The Files process loads and saves bookmarks through the registry. Persistence across boots requires a writable registry volume. [Registry storage and saving](../svc/svc.regd.md#runtime-creation-and-saving)

Files sorts and filters the complete directory listing. Detail and compact views create widgets for the visible rows and a small scrolling margin. Open and Save dialogs use the same listing.

## Image previews

Open the preview panel and select a PNG or an uncompressed 24- or 32-bit true-colour TGA. Files fits the complete image within 176 by 176 pixels and preserves transparency. A directory listing alone does not read any image files.

Each Files window keeps its eight most recently used thumbnails across selection, sorting, filtering and view changes. Navigation, a filesystem refresh or closing the window clears the cache. An image already being decoded can finish in the background and enter the cache. Returning to that image reuses the running request. TGA previews use one file read for images up to 8 MiB when a temporary buffer is available. Larger images read only the required source rows. PNG previews use the existing PNG decoder, with a 16 MiB encoded-file limit. Unsupported or unreadable images retain their file information.

To try the packaged PNG, open `/sys` in Files and select `sausage_icon-icons.com_6077.png`. The ISO 9660 filename is one character shorter than the source filename. The same directory contains `background.tga` for testing a wide image.

## Open and Save dialogs

Notepad and Settings open Files in picker mode. The dialog shares the browser's navigation, bookmarks, filter and preview. Select a file or type its path in the **File name** field, then click **Open** or **Save**. In narrow windows the action buttons move below the field to leave room for the path. Saving over an existing file requires a second confirmation. Cancel and the window close button dismiss the picker.

Call ShowOpen or ShowSave with the caller's window ID, title, starting directory, optional extension, callback and callback context. ShowSave also accepts an initial filename before the extension. The callback receives an allocated absolute path to free, or nil on cancellation. Destroying the calling window dismisses its picker without calling back into the closing application.
