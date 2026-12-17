# Composed kernel sources

The layer layout follows `tizoc/shen-jit` v0.20 (`af39109`) and the
shen-compose 0.4.0 layer format.  The files in this directory are maintained
by shen-lua and are not copied into `klambda/`.  The `locations` layer is the
first port-owned layer.  It requires the registered `lua.with-source`
primitive; the primitive and its differential tests land with the loading
override family.

The upstream project is BSD-3-Clause.  Preserve its license when importing
additional layer files.
