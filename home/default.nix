{ config, pkgs, inputs, hostSettings, ... }:
let
  creds = import (inputs.creds + "/factorio.nix");
in
{
  home.username = "hendrikf";
  home.homeDirectory = "/home/hendrikf";

  imports = [
    inputs.caelestia-shell.homeManagerModules.default
    ./hyprland.nix
  ];

  # Shell
  programs.bash = {
    enable = true;
    initExtra = ''
      eval "$(starship init bash)"
      '';
  };
  programs.fish = {
    enable = true;
    shellAliases = {
      ls = "eza";
      ll = "eza -l";
      la = "eza -la";
      z = "cd";
    };
    interactiveShellInit = ''
      starship init fish | source
      zoxide init fish --cmd cd | source
      fish_config theme choose "Dracula Official"
      '';
    functions = {
      fish_right_prompt = {
        body = ''
          mommy -1 -s $status
          '';
      };
    };
  };

  programs.kitty = {
    enable = true;
    font = {
      name = "JetBrainsMono Nerd Font";
      size = 12;
    };
    settings = {
      background_opacity = "0.6";
      dynamic_background_opacity = true;
    };
  };

  programs.neovim = {
    enable = true;
    withRuby = false;
    withPython3 = false;
    viAlias = true;
    vimAlias = true;
    plugins = with pkgs.vimPlugins; [
      lazy-nvim
      lualine-nvim
      presence-nvim
    ];
  };

  # Caelestia Shell
  programs.caelestia = {
    enable = true;
    systemd = {
      enable = true;
      target = "graphical-session.target";
      environment = [];
    };
    settings = {
      background = {
        wallpaperEnabled = false;
      };
      paths = {
        wallpaperDir = "~/Pictures/Wallpapers";
      };
      notifs = {
        clearThreshold = 0.3;
        defaultExpireTimeout = 5000;
        expandThreshold = 20;
        openExpanded = false;
        actionOnClick = false;
        expire = true;
      };
      dashboard.mediaUpdateInterval = 1000;
      bar = {
        statusIcons = [
          { id = "battery"; enabled = hostSettings.showBattery; }
          { id = "network"; enabled = true; }
          { id = "bluetooth"; enabled = true; }
          { id = "microphone"; enabled = true; }
          { id = "audio"; enabled = true; }
        ];
        workspaces = {
          activeIndicator = true;
          perMonitorWorkspaces = false;
        };
        clock.showDate = true;
      };
      launcher = {
        maxWallpapers = 9;
        };
        services = {
          brightnessIncrement = 0.05;
        };
    };
      cli = {
        enable = true;
        settings.theme.enableGtk = false;
      };
  };

  # Dotfiles
  xdg.configFile."nvim".source = ../dotfiles/nvim;
  xdg.configFile."fastfetch".source = ../dotfiles/fastfetch;
  xdg.configFile."yazi".source = ../dotfiles/yazi;
  xdg.configFile."niri".source = ../dotfiles/niri;
  xdg.configFile."bongocat".source = ../dotfiles/bongocat;
  xdg.configFile."fish/themes/Dracula Official.theme".source = ../dotfiles/fish/themes/dracula;

  # Wayland Bongo Cat service (replaces broken autostart in hyprland.lua & works in Niri too)
  systemd.user.services.bongocat = {
    Unit = {
      Description = "Wayland Bongo Cat overlay";
      After = [ "graphical-session.target" ];
      PartOf = [ "graphical-session.target" ];
      X-Restart-Triggers = [ "${config.xdg.configFile."bongocat".source}" ];
    };
    Service = {
      ExecStart = "${pkgs.wayland-bongocat}/bin/bongocat";
      Restart = "on-failure";
      RestartSec = 3;
      Slice = "session.slice";
    };
    Install = {
      WantedBy = [ "graphical-session.target" ];
    };
  };
  
  # Starship
  programs.starship = {
    enable = true;
    settings = builtins.fromTOML  (builtins.readFile ../dotfiles/starship/starship.toml);
  };

  # Git
  programs.git = {
    enable = true;
    settings = {
      user = {
      name = "Hangover64";
      email = "hendrikfarnkopf@pm.me";
      };
    };
  };

  # Packages
  home.packages = with pkgs; [
    # GUI Apps
    drawio
    okteta
    stellarium
    proton-pass
    wxmaxima
    proton-drive-cli
    protonmail-desktop
    gws
    obsidian
    spotify
    discord
    discord-phoenix
    kdePackages.dolphin
    (vivaldi.override {
      proprietaryCodecs = true;
    })
    vivaldi-ffmpeg-codecs
    tor-browser
    arti
    libreoffice
    pavucontrol
    networkmanagerapplet
    lunar-client
    qalculate-gtk
    insomnia
    localsend
    qbittorrent
    (brave.override {
      commandLineArgs = [
        "--ozone-platform=wayland"
        "--disable-features=WaylandFractionalScaleV1,OutdatedBuildDetector,UseChromeOSDirectVideoDecoder"
      ];
    })
    telegram-desktop
    rclone
    wireshark
    epic-games-launcher
    bitwarden-desktop
    #winboat

    # Misc
    steamcmd
    antigravity-ide
    (factorio-space-age.override {
      username = creds.username;
      token = creds.token;
    })
    atanks
    heroic-unwrapped
    freeciv_qt
    wayland-bongocat

    #Jetbrains
    intellij-idea
    rust-rover
    ruby-mine
    webstorm
    clion
    rider
    goland

    #cli
    ani-cli
    qt6.qtbase
    zathura
    mommy
    jdk21
    (lib.lowPrio jdk25)
    gvfs
    gnome-keyring
    stress-ng
    powerstat
    shadowsocks-rust
    cava
    rpi-imager
    antigravity-cli
    #Developement
    vscode
    android-tools
    scrcpy
    lua-language-server
    discordo
    unityhub
    gitlab-runner
    eslint
    snx-rs
    cmake
    ninja
    dotnet-sdk

  ];

  fonts.fontconfig.enable = true;
  programs.home-manager.enable = true;
  home.stateVersion = "26.05";
}

