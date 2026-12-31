# With `cpu`, a kernel compiled for that processor. It leaves out what only kernel
# developers use, because that takes time at every start, for nothing. Everything
# that protects the menu stays as in the kernel of NixOS.
{ config, lib, pkgs, ... }:
let
  inherit (lib.kernel) yes no unset;
  inherit (config.mistral) cpu;
in
{
  boot.kernelPackages = lib.mkIf (cpu != null) (pkgs.linuxPackagesFor (pkgs.linuxPackages.kernel.override {
    argsOverride = {
      # This matters for ordinary code only. For hashing and encryption, the kernel
      # picks the fastest code for the processor at every start anyway.
      extraMakeFlags = [ "KCFLAGS=-march=${cpu}" ];
      ignoreConfigErrors = true;
      structuredExtraConfig = lib.mapAttrs (_: lib.mkForce) {
        # Tracing. It looks at every function of every module as it is loaded.
        FUNCTION_TRACER = no;
        FUNCTION_PROFILER = unset;
        STACK_TRACER = unset;
        FTRACE_SYSCALLS = no;
        # Debug information, and what depends on it.
        DEBUG_INFO = unset;
        DEBUG_INFO_NONE = yes;
        DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT = unset;
        DEBUG_INFO_REDUCED = unset;
        DEBUG_INFO_BTF = unset;
        MODULE_ALLOW_BTF_MISMATCH = unset;
        SCHED_CLASS_EXT = unset;
        # Lets all processor cores prepare the memory, instead of the first alone.
        DEFERRED_STRUCT_PAGE_INIT = yes;
        # What it takes to read the second file. An SSD needs a tenth of a second to
        # get ready. Built in, that passes while the kernel starts; as modules, these
        # would only begin after it.
        BLK_DEV_NVME = yes;
        BLK_DEV_LOOP = yes;
        SQUASHFS = yes;
        VFAT_FS = yes;
        NLS_CODEPAGE_437 = yes;
        NLS_ISO8859_1 = yes;
        EFIVAR_FS = yes;
      };
    };
  }));
}
