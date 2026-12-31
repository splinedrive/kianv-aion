# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

{ pkgs, cross }:
let
  linux = pkgs.fetchurl {
    url = "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.6.tar.xz";
    hash = "sha256-1FCrIV3k4fi7heD0IWdg+jP9AktFJrFE9M4NkBKynJ4=";
  };
  upstream = pkgs.fetchgit {
    url = "https://github.com/riscv-software-src/opensbi.git";
    rev = "bd613dd92113f683052acfb23d9dc8ba60029e0a"; # v1.6
    hash = "sha256-X3j+4hdNDq36O/vFdlnd/QvDVIkXtvFbheFaZwf4GQY=";
  };
  opensbi = pkgs.runCommand "opensbi-1.6-src" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    cp -r ${upstream} "$out"
    chmod -R u+w "$out"
    patchShebangs "$out/scripts"
  '';
in {
  linux = pkgs.runCommandCC "aion-linux-6.12.6" {
    nativeBuildInputs = [ cross pkgs.bc pkgs.flex pkgs.bison pkgs.perl pkgs.python3 pkgs.xz ];
    buildInputs = [ pkgs.openssl ];
    hardeningDisable = [ "all" ];
    ARCH = "riscv";
    CROSS_COMPILE = "riscv64-unknown-linux-gnu-";
    KBUILD_BUILD_TIMESTAMP = "1970-01-01 UTC";
    KBUILD_BUILD_USER = "aion";
    KBUILD_BUILD_HOST = "nix";
  } ''
    tar -xf ${linux}
    cd linux-6.12.6
    patchShebangs scripts arch/riscv
    make defconfig
    scripts/kconfig/merge_config.sh -m .config ${../sw/linux/kianv-aion.config}
    make olddefconfig
    make -j"$NIX_BUILD_CORES" Image
    mkdir "$out"
    cp arch/riscv/boot/Image modules.builtin modules.builtin.modinfo .config "$out/"
  '';

  opensbi-src = opensbi;
  opensbi = pkgs.runCommand "aion-opensbi-1.6" {
    nativeBuildInputs = [ cross pkgs.python3 pkgs.dtc ];
  } ''
    make -C ${opensbi} O="$PWD/obj" -j"$NIX_BUILD_CORES" \
      CROSS_COMPILE=riscv64-unknown-linux-gnu- PLATFORM=generic \
      PLATFORM_RISCV_ISA=rv64imafdc_zicsr_zifencei \
      FW_TEXT_START=0x80000000 FW_JUMP_ADDR=0x80200000 FW_JUMP_FDT_ADDR=0x87F00000
    install -Dm644 obj/platform/generic/firmware/fw_jump.bin "$out/fw_jump.bin"
  '';
}
