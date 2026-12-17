# Composed kernel sources

The layer uses shen-compose 0.4.0 on the verified 43.9 release source.
Run `make compose` to compile the layer with the local shen-lua checkout.
Run `make check-generated` to regenerate in a temporary directory and compare
both shen-lua and shen-jit 0.20 output to the committed KL and SHA256.
For an import, run `make review-kernel OLD=/old/sources NEW=/new/sources`.

Only the development scripts download tools. Archive hashes for Linux
x86-64, Linux arm64 and macOS arm64 are in tools/host-archives.sha256.
The shell wrapper verifies those archives before unpacking them for use.
Compiler inputs and outputs are separate from pristine klambda/ trees.

The feature manifest follows tizoc/shen-jit's layer convention. Each definition
resets the fresh-name generator so compilation order cannot rename later forms.
