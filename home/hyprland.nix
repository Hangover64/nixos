{ config, pkgs, lib, hostSettings, ... }:
let
  wallpaperRotator = pkgs.writeShellApplication {
    name = "wallpaper-rotator";
    runtimeInputs = with pkgs; [
      python3
      hyprland
      imagemagick
      coreutils
    ];
    text = ''
      export PATH="$PATH:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
      exec ${pkgs.bash}/bin/bash ${../wallpaper.sh} "$@"
    '';
  };
in
{
  home.packages = [ wallpaperRotator ];

  xdg.configFile."hypr/hyprland.lua" = {
    source = ./hyprland.lua;
  };
  xdg.configFile."hypr/laptop/monitors.lua" = {
    source = ../hosts/laptop/monitors.lua;
  };
  xdg.configFile."hypr/laptop/cursor.lua" = {
    source = ../hosts/laptop/cursor.lua;
  };
  xdg.configFile."hypr/desktop/monitors.lua" = {
    source = ../hosts/desktop/monitors.lua;
  };
  xdg.configFile."hypr/desktop/cursor.lua" = {
    source = ../hosts/desktop/cursor.lua;
  };

  # Hyprpaper daemon for independent per-monitor wallpapers
  services.hyprpaper = {
    enable = true;
    systemdTarget = "graphical-session.target";
    settings = {
      splash = false;
    };
  };

  # Only run hyprpaper when inside a Hyprland session (skip on Niri)
  systemd.user.services.hyprpaper.Unit.ConditionEnvironment = lib.mkForce [
    "WAYLAND_DISPLAY"
    "HYPRLAND_INSTANCE_SIGNATURE"
  ];

  # Orientation-aware per-monitor wallpaper rotation every 5 minutes
  systemd.user.services.wallpaper-rotator = {
    Unit = {
      Description = "Rotate per-monitor wallpapers (hyprpaper + caelestia theme)";
      ConditionEnvironment = [
        "WAYLAND_DISPLAY"
        "HYPRLAND_INSTANCE_SIGNATURE"
      ];
      After = [
        "graphical-session.target"
        "hyprpaper.service"
      ];
      Wants = [ "hyprpaper.service" ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${wallpaperRotator}/bin/wallpaper-rotator";
      Slice = "session.slice";
    };
  };

  systemd.user.timers.wallpaper-rotator = {
    Unit = {
      Description = "Rotate per-monitor wallpapers every 5 minutes";
      PartOf = [ "graphical-session.target" ];
    };
    Timer = {
      OnActiveSec = "2s";
      OnUnitActiveSec = "5m";
      Unit = "wallpaper-rotator.service";
    };
    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };
}
