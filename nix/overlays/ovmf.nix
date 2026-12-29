# UEFI firmware with Secure Boot / TPM / HTTP boot support but *without* the
# SMM requirement, so it also boots on the i440fx ("pc") machine type.
#
# msVarsTemplate (a vars template with Microsoft's Secure Boot keys enrolled,
# OVMF_VARS.ms.fd) is off: on edk2-stable202611 that build step hangs forever
# when SMM is not required. It boots the firmware under QEMU/TCG and drives
# the EFI shell with Debian's edk2-vars-generator.py, which waits for shell
# prompts with no timeout. nixpkgs' OVMFFull (SMM required) still builds it
# fine. Secure Boot still works; keys have to be enrolled per VM.
self: super: {
  OVMF-nosmm = (super.OVMF.override {
    secureBoot = true;
    tpmSupport = true;
    tlsSupport = true;
    httpSupport = true;
    systemManagementModeRequired = false;
  }).overrideAttrs {
    # Offloaded to the remote builders (nix-client/setup.sh).
    requiredSystemFeatures = [ "big-parallel" ];
  };
}
