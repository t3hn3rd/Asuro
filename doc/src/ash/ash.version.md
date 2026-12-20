# ash.version

Defines the Asuro Shell version as independent numeric major, minor and patch components. `VersionText` formats these components into a caller-provided buffer as `major.minor.patch`, using the portable Ash string utilities and no kernel dependencies or dynamic allocation. The initial version is `1.0.0`.

Increment the minor component for new functionality and reset the patch component to zero. Increment the patch component for bug fixes and compatible maintenance changes. Reserve major changes for an agreed breaking change in Ash's public interface. Ash's version is independent of the Asuro kernel version.
