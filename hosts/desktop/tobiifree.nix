{ pkgs, inputs, ... }:
let
  system = pkgs.stdenv.hostPlatform.system;
  tobiifreePkgs = inputs.tobiifree.packages.${system};
in
{
  environment.systemPackages = [
    tobiifreePkgs.tobiifreed
    tobiifreePkgs.tobiifree-overlay
  ];

  # Equivalent to assets/99-tobii.rules so your user can claim the USB device
  services.udev.extraRules = ''
    SUBSYSTEM=="usb", ATTR{idVendor}=="2104", ATTR{idProduct}=="0313", MODE="0660", TAG+="uaccess"
    SUBSYSTEM=="usb", ATTR{idVendor}=="2104", ATTR{idProduct}=="0102", MODE="0660", TAG+="uaccess"
  '';
}
