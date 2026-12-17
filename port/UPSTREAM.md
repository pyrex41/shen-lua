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

## Bifrost contract v1

The optional root profile describes the default 43.9 load layer. With the
standard Bifrost CLI from the port-compose branch (tested at
6e053013526473e9b81532785be2cdb35b1f984a), run

```sh
BIFROST=/absolute/path/to/bifrost tools/check-bifrost.sh
```

The script verifies both kernel archives, reviews the 43.8 to 43.9 change,
composes into a fresh directory and checks the result against the standalone
shen-compose 0.4.0 invocation. Bifrost recomposes and checks inventory and
bytes before running the probe. The probe boots pristine 43.9 KL, lowers the
generated definition and exercises source scope on success and failure.
It reports the live kernel version. Bifrost rejects a mismatched version.
The CLI is optional and does not participate in installation or startup.
The port matrix and strict native certification are separate checks.
