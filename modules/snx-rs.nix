{ config, pkgs, ... }:
let unstable = import <nixos-unstable> {};
in {

  systemd.services.snx-rs = {
    enable = true;
    description = "SNX-RS VPN client for Linux";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
        ExecStart = "${unstable.pkgs.snx-rs}/bin/snx-rs -m command -l debug";
        Type = "simple";
    };
  };
  
  # update the firewall rule to allow keepalive traffic
  networking.firewall.checkReversePath = "loose";
