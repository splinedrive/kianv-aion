# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

{
  # Usage: nix develop -c make bios
  # Vivado is not packaged: the installed AMD Vivado 2025.2 is used for implementation.
  description = "KianV AION - RV64GC SoC (AION microarchitecture) EDA environment";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      rv64 = pkgs.pkgsCross.riscv64;            # riscv64-unknown-linux-gnu, rv64gc/lp64d
      rv64e = pkgs.pkgsCross.riscv64-embedded;  # riscv64-none-elf (bare metal)
      fetch = src: pkgs.fetchgit (src // {
        fetchSubmodules = src.name == "pythondata-software-picolibc";
      });
      # LiteX appends to a copied header and replaces its picolibc copy on rebuild.
      # Store permissions must not make either build artifact immutable.
      sources = map (src: if src.name != "litex" then fetch src else
        pkgs.runCommand "litex" {} ''
          cp -r ${fetch src} "$out"
          chmod -R u+w "$out"
          substituteInPlace "$out/litex/soc/software/libc/Makefile" \
            --replace-fail 'cp $< $@' 'install -m 644 $< $@' \
            --replace-fail 'cp -a $(PICOLIBC_DIRECTORY)' 'cp -R --no-preserve=mode $(PICOLIBC_DIRECTORY)'
        '') (import ./litex/sources.nix);
    in {
      packages.${system} = import ./scripts/boot-deps.nix { inherit pkgs; cross = rv64.buildPackages.gcc; };
      devShells.${system}.default = pkgs.mkShell {
        packages = with pkgs; [
          # board / boot media
          openfpgaloader dtc dosfstools mtools e2fsprogs
          # cross compilers
          rv64.buildPackages.gcc
          rv64e.buildPackages.gcc
          # misc
          (python3.withPackages (p: with p; [
            colorama packaging pyserial requests pyyaml setuptools
          ]))
          gnumake meson ninja pkg-config zlib
        ];
        shellHook = ''
          export LITEX_ENV_CC_TRIPLE=riscv64-none-elf
          export PYTHONNOUSERSITE=1
          export PYTHONPATH="${pkgs.lib.makeSearchPath "" sources}"
          export AION_ROOT=$PWD
        '';
      };
    };
}
