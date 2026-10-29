{
  config,
  lib,
  pkgs,
  nixpkgs,
  pkgs-unstable,
  opifan,
  ...
}: let
  domain = "qdice.wtf";

  clientConfig."m.homeserver".base_url = "https://${domain}";
  serverConfig."m.server" = "${domain}:443";

  # Helper for private virtual hosts with DNS challenge TLS and IP filtering
  makePrivateHost = name: proxyConfig: {
    "${name}.${domain}" = {
      extraConfig = ''
        tls {
          dns porkbun {
            api_key {env.PORKBUN_API_KEY}
            api_secret_key {env.PORKBUN_SECRET_API_KEY}
          }
        }
        @local remote_ip 192.168.0.0/16 10.0.0.0/8 127.0.0.1
        handle @local {
          ${proxyConfig}
        }
        handle {
          respond 403
        }
      '';
    };
  };
in {
  # =========================================================================
  #      Base NixOS Configuration
  # =========================================================================
  # nix run nixpkgs#colmena apply -- --impure

  nixpkgs.overlays = [
    (_: _: {
      matrix-synapse = pkgs-unstable.matrix-synapse;
      mautrix-telegram = pkgs-unstable.mautrix-telegram;
    })
  ];

  sops = import ./sops.nix;

  # Set your time zone.
  time.timeZone = "Atlantic/Canary";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    # Manual optimise storage: nix-store --optimise
    # https://nixos.org/manual/nix/stable/command-ref/conf-file.html#conf-auto-optimise-store
    auto-optimise-store = true;
    builders-use-substitutes = true;
    # enable flakes globally
    experimental-features = ["nix-command" "flakes"];
  };
  nix.gc = {
    automatic = true;
    dates = "daily";
    options = "--delete-older-than 7d";
  };

  # make `nix run nixpkgs#nixpkgs` use the same nixpkgs as the one used by this flake.
  nix.registry.nixpkgs.flake = nixpkgs;
  # make `nix repl '<nixpkgs>'` use the same nixpkgs as the one used by this flake.
  environment.etc."nix/inputs/nixpkgs".source = "${nixpkgs}";
  nix.nixPath = ["/etc/nix/inputs"];

  # List packages installed in system profile. To search, run:
  # $ nix search wget
  #
  # TODO feel free to add or remove packages here.
  environment.systemPackages = with pkgs; [
    neovim

    # networking
    mtr # A network diagnostic tool
    iperf3 # A tool for measuring TCP and UDP bandwidth performance
    nmap # A utility for network discovery and security auditing
    ldns # replacement of dig, it provide the command `drill`
    socat # replacement of openbsd-netcat
    tcpdump # A powerful command-line packet analyzer
    htop
    btop
    ncdu
    busybox
    file
    which
    tree
    gnused
    gawk
    jq

    # archives
    zip
    xz
    unzip
    p7zip
    zstd
    gnutar

    # misc
    stress-ng
    lm_sensors
    opifan.packages.${pkgs.stdenv.hostPlatform.system}.wiringOP
    opifan.packages.${pkgs.stdenv.hostPlatform.system}.opifancontrol
    fastfetch
    sqlite
    mailutils
    synapse-admin

    # servers - is this still necessary?
    nfs-utils
    ntfs3g

    # Radio
    dump1090-fa
    rtl-sdr
    rtl-ais
    rtl_433
    python313Packages.meshtastic
    mosquitto # for mosquitto_sub debugging

    # stop annoying $TERM complaints
    kitty.terminfo
  ];

  # replace default editor with neovim
  environment.variables.EDITOR = "nvim";

  virtualisation.docker = {
    enable = false;
  };

  services.openssh = {
    enable = true;
    settings = {
      X11Forwarding = true;
      PermitRootLogin = "prohibit-password"; # disable root login with password
      PasswordAuthentication = false; # disable password login
    };
    openFirewall = true;
  };

  systemd.tmpfiles.rules = builtins.concatLists [
    # Type | Path | Mode | User | Group | Age | Argument
    [
      "d /srv 0775 root users - -"
      "d /srv/backup 0770 root users - -"

      # immich - this might be because of an initial mismatch between db and fs.
      "d /srv/photos 0770 immich immich - -"
      "d /srv/photos/encoded-video 0770 immich immich - -"
      "f /srv/photos/encoded-video/.immich 0770 immich immich - -"
      "d /srv/photos/library 0770 immich immich - -"
      "f /srv/photos/library/.immich 0770 immich immich - -"
      "d /srv/photos/upload 0770 immich immich - -"
      "f /srv/photos/upload/.immich 0770 immich immich - -"
      "d /srv/photos/profile 0770 immich immich - -"
      "f /srv/photos/profile/.immich 0770 immich immich - -"
      "d /srv/photos/thumbs 0770 immich immich - -"
      "f /srv/photos/thumbs/.immich 0770 immich immich - -"
      "d /srv/photos/backups 0770 immich immich - -"
      "f /srv/photos/backups/.immich 0770 immich immich - -"

      "d /var/lib/hass/zhaquirks 0754 hass hass -"
      "C /var/lib/hass/zhaquirks/esphome_particles_quirks.py 0644 hass hass - ${./esphome_particles_quirks.py}"
    ]
  ];

  services.rpcbind.enable = true;
  services.nfs.server = {
    enable = true;
    mountdPort = 892;
    statdPort = 4000;
    exports = ''
      /srv         192.168.8.0/24(rw,no_subtree_check,no_root_squash,insecure)
      /srv/backup  192.168.8.0/24(rw,nohide,crossmnt,no_subtree_check,no_root_squash,insecure)
      /srv/photos  192.168.8.0/24(rw,nohide,crossmnt,no_subtree_check,no_root_squash,insecure)
      /srv/sdd     192.168.8.0/24(rw,nohide,crossmnt,no_subtree_check,no_root_squash,insecure)
    '';
  };

  systemd.services.nfs-reexport-sdd = {
    after = [ "srv-sdd.mount" "nfs-server.service" ];
    bindsTo = [ "srv-sdd.mount" ];
    wantedBy = [ "srv-sdd.mount" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.nfs-utils}/bin/exportfs -r";
    };
  };

  systemd.services.backup-sync = (import ./backup.nix { inherit pkgs; }) // {
    after = [ "srv-sdd.mount" ];
    bindsTo = [ "srv-sdd.mount" ];
  };
  systemd.timers.backup-sync = {
    description = "Run backup sync daily";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "04:00";
      Persistent = true;
      RandomizedDelaySec = "30m";
    };
  };

  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [
    111 # rpcbind
    2049 # nfs
    892 # mountd
    4000 # statd
    80 # http
    443 #https
    51413 # transmission
    8020 # zigbee
    8080 # RTL stuff
    8883 # mqtt (TLS)
    41447 # potato-mesh
  ];
  networking.firewall.allowedUDPPorts = [
    111 # rpcbind
    2049 # nfs
    892 # mountd
    4000 # statd
    51413 # transmission
  ];

  programs = {
    bash = {
      shellAliases = {
        nv = "nvim";
      };
      interactiveShellInit = ''
        set -o vi
        set show-mode-in-prompt on
        set vi-cmd-mode-string "\1\e[2 q\2"
        set vi-ins-mode-string "\1\e[6 q\2"
      '';
    };
    fish.enable = true;
  };

  systemd.services.led-control = {
    description = "Orange Pi 5 LED gimmick";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" "sshd.service" ];
    wants = [ "network-online.target" "sshd.service" ];

    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.bash}/bin/bash ${pkgs.writeShellScript "disable-blue-enable-green-led" ''
        echo none > /sys/class/leds/blue:indicator-1/trigger
        echo 0 > /sys/class/leds/blue:indicator-1/brightness

        echo default-on > /sys/class/leds/green:indicator-2/trigger
      ''}";
      RemainAfterExit = true;
    };
  };

  services.immich = {
    enable = true;
    host = "0.0.0.0";
    port = 2283;
    accelerationDevices = null;
    mediaLocation = "/srv/photos";
    openFirewall = false;
  };
  users.users.immich.extraGroups = [ "video" "render" "users" ];

  services.transmission = {
    enable = true;
    package = pkgs.transmission_4;
    openRPCPort = true;
    openPeerPorts = true;
    settings = {
      "download-dir" = "/srv/sdd/transmission";
      "incomplete-dir-enabled" = false;
      "rpc-bind-address" = "127.0.0.1";
      "rpc-authentication-required" = false;
      "rpc-host-whitelist-enabled" = false;
      "rpc-whitelist-enabled" = false;
      "ratio-limit" = "2.0";
      "ratio-limit-enabled" = true;
      "idle-seeding-limit" = 60;
      "idle-seeding-limit-enabled" = true;
    };
    downloadDirPermissions = "775";
  };
  systemd.services.transmission.serviceConfig.UMask = lib.mkForce "0002";
  systemd.services.transmission = {
    after = [ "srv-sdd.mount" ];
    bindsTo = [ "srv-sdd.mount" ];
    wantedBy = lib.mkForce [ "srv-sdd.mount" ];
  };
  systemd.services.sonarr = {
    after = [ "srv-sdd.mount" ];
    bindsTo = [ "srv-sdd.mount" ];
    wantedBy = lib.mkForce [ "srv-sdd.mount" ];
  };
  systemd.services.radarr = {
    after = [ "srv-sdd.mount" ];
    bindsTo = [ "srv-sdd.mount" ];
    wantedBy = lib.mkForce [ "srv-sdd.mount" ];
  };
  systemd.services.prowlarr = {
    after = [ "srv-sdd.mount" ];
    bindsTo = [ "srv-sdd.mount" ];
    wantedBy = lib.mkForce [ "srv-sdd.mount" ];
  };
  users.users.transmission = {
    isSystemUser = true;
    extraGroups = ["users" "media"];
  };
  services.sonarr = {
    enable = true;
    openFirewall = false;
    environmentFiles = [ config.sops.secrets.sonarr_env.path ];
  };
  users.users.sonarr = {
    extraGroups = ["users" "transmission" "media"];
  };
  services.radarr = {
    enable = true;
    openFirewall = false;
    environmentFiles = [ config.sops.secrets.radarr_env.path ];
  };
  users.users.radarr = {
    extraGroups = ["users" "transmission" "media"];
  };
  services.prowlarr = {
    enable = true;
    openFirewall = false;
    environmentFiles = [ config.sops.secrets.prowlarr_env.path ];
  };

  users.users.hass.extraGroups = ["users"];

  services.caddy = {
    enable = true;
    package = pkgs.caddy.withPlugins {
      plugins = [ "github.com/caddy-dns/porkbun@v0.3.1" ];
      hash = "sha256-JtzeWz9GdW/+1Qft5nU9diPkFQvPGxQkgR8n8w+ryoI=";
    };
    virtualHosts = {
      # public
      "carcelera.com" = {
        extraConfig = ''
          handle /presskit {
            redir * /presskit/ 308
          }
          handle /presskit/* {
            root * ${./presskit}
            uri strip_prefix /presskit
            file_server
          }
          handle {
            redir https://store.steampowered.com/app/4929080/Carcelera/ 302
          }
        '';
      };
      "qdice.wtf" = {
        extraConfig = ''
          handle / {
            header Content-Type text/html
            respond <<HTML
${builtins.readFile ./landing.html}
HTML
          }
          redir /carcelera-feedback* https://forms.gle/hPk4ycDaB6vxDste8 302
          handle_path /.well-known/matrix/server {
            header Content-Type application/json
            header Access-Control-Allow-Origin *
            respond `${builtins.toJSON serverConfig}` 200
          }

          handle_path /.well-known/matrix/client {
            header Content-Type application/json
            header Access-Control-Allow-Origin *
            respond `${builtins.toJSON clientConfig}` 200
          }

          reverse_proxy 127.0.0.1:8008
        '';
      };
    }
    // makePrivateHost "immich" "reverse_proxy localhost:2283"
    // {
      # "mesh.qdice.wtf" = {
        # extraConfig = ''
          # reverse_proxy 127.0.0.1:41447
        # '';
      # };
      "mesh.qdice.wtf" = {
        extraConfig = ''
          reverse_proxy 127.0.0.1:3000
        '';
      };
      "mdfried.qdice.wtf" = {
        extraConfig = ''
          redir https://github.com/benjajaja/mdfried
        '';
      };
    }
    # private
    // makePrivateHost "ha" "reverse_proxy localhost:8123"
    // makePrivateHost "vault" ''
      reverse_proxy 127.0.0.1:8222 {
        header_up X-Real-IP {remote_host}
      }
    ''
    // makePrivateHost "mealie" "reverse_proxy localhost:9000"
    // makePrivateHost "sonarr" "reverse_proxy localhost:8989"
    // makePrivateHost "radarr" "reverse_proxy localhost:7878"
    // makePrivateHost "transmission" "reverse_proxy localhost:9091"
    // makePrivateHost "cockpit" "reverse_proxy localhost:9090"
    ;
  };
  systemd.services.caddy = {
    after = [ "sops-nix.service" ];
    wants = [ "sops-nix.service" ];
    serviceConfig.EnvironmentFile = config.sops.secrets.porkbun_secret.path;
  };
  # security.pki.certificateFiles = [ "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt" ];

  services.opifancontrol = {
    enable = true;
    fans."cpu" = {
      fanGpioPin = 6;
      tempLow = 35;
      tempMed = 45;
      tempHigh = 50;
      fanLow = 30;
      fanMed = 50;
      fanHigh = 60;
      debug = false;
    };
    fans."closet" = {
      fanGpioPin = 22;
      tempLow = 40;
      tempMed = 50;
      tempHigh = 60;
      fanLow = 20;
      fanMed = 30;
      fanHigh = 40;
      debug = false;
    };
    boardType = "orangepi5plus";
  };


  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_15;
    authentication = pkgs.lib.mkOverride 10 ''
      local all all trust
      host synapse synapse ::1/128 md5
      host synapse synapse 127.0.0.1/32 md5
    '';
  };

  services.matrix-synapse = {
    enable = true;
    extras = [
      "oidc"
      "systemd"
      "url-preview"
      # "cache-memory", "jwt", "oidc", "postgres", "redis", "saml2", "sentry", "systemd", "url-preview"
      # "user-search"
    ];
    settings = import ./matrix-synapse.nix { inherit config lib; };
    extraConfigFiles = [
      config.sops.secrets.homeserver_secrets_yaml.path
    ];
  };
  services.mautrix-telegram = {
    enable = true;
    package = pkgs-unstable.mautrix-telegram;
    settings = import ./mautrix-telegram.nix;
    environmentFile = config.sops.secrets.mautrix_telegram_env.path;
  };
  services.mautrix-whatsapp = {
    enable = true;
    package = pkgs-unstable.mautrix-whatsapp;
    settings = import ./mautrix-whatsapp.nix;
    environmentFile = config.sops.secrets.mautrix_whatsapp_env.path;
  };
  systemd.services.postgresql.postStart = ''
    PSQL="${config.services.postgresql.package}/bin/psql -U postgres"
    DB_PASSWORD=$(cat ${config.sops.secrets.postgresql_synapse_password.path})
    $PSQL -tAc "SELECT 1 FROM pg_database WHERE datname='synapse'" | grep -q 1 || $PSQL -tAc "CREATE DATABASE synapse OWNER synapse ENCODING 'UTF8' LC_COLLATE='C' LC_CTYPE='C' TEMPLATE template0"
    $PSQL -tAc "SELECT 1 FROM pg_roles WHERE rolname='synapse'" | grep -q 1 || $PSQL -tAc "CREATE USER synapse WITH PASSWORD '$DB_PASSWORD'"
    $PSQL -tAc "GRANT ALL PRIVILEGES ON DATABASE synapse TO synapse"
    $PSQL -d synapse -tAc "GRANT ALL ON SCHEMA public TO synapse"
  '';
  systemd.services.postgresql = {
    after = [ "sops-nix.service" ];
    wants = [ "sops-nix.service" ];
  };
  systemd.services.matrix-synapse = {
    after = [ "sops-nix.service" ];
    wants = [ "sops-nix.service" ];
  };

  services.home-assistant = {
    enable = true;
    openFirewall = false;
    config = {
      homeassistant = {
        name = "Home";
        # latitude = "!secret latitude";
        # longitude = "!secret longitude";
        # elevation = "!secret elevation";
        unit_system = "metric";
        time_zone = "UTC";
      };
      frontend = {
        themes = "!include_dir_merge_named themes";
      };
      http = {
        use_x_forwarded_for = true;
        trusted_proxies = [
          "127.0.0.1"
          "::1"
        ];
      };
      mobile_app = {};
      recorder = {
        db_url = "sqlite:////var/lib/hass/home-assistant_v2.db";
      };
      automation = "!include automations.yaml";
      history = {};
      zha = {
        zigpy_config = {
          ota = {
            extra_providers = [
              {
                type = "advanced";
                warning = "I understand I can *destroy* my devices by enabling OTA updates from files. Some OTA updates can be mistakenly applied to the wrong device, breaking it. I am consciously using this at my own risk.";
                path = "/var/lib/hass/zigpy_ota";
              }
            ];
          };
          serial = {
            port = "socket://slzb-06.lan:6638";
            baudrate = 115200;
          };
        };
        database_path = "/var/lib/hass/zigbee.db";
        enable_quirks = true;
        custom_quirks_path = "/var/lib/hass/zhaquirks/";
      };
      # logger = {
        # default = "info";
        # logs = {
          # zigpy = "debug";
          # zha = "debug";
          # zigpy_znp = "debug";
        # };
      # };
    };
    package = pkgs-unstable.home-assistant.override {
      extraPackages = ps:
        with ps; [
          gtts
          python-kasa
          aemet-opendata
          transmission-rpc
          aiopyarr
          zigpy-znp
        ];
    };
  };
  

  services.cockpit = {
    enable = true;
    openFirewall = false;
    port = 9090;
    settings.WebService.Origins = lib.mkForce "https://cockpit.qdice.wtf https://localhost:9090";
  };

  services.udev.packages = with pkgs; [
    rtl-sdr
  ];

  services.postfix = {
    enable = true;
    setSendmail = true;
    
    config = {
      # Listen only on localhost
      inet_interfaces = "localhost";
      inet_protocols = "ipv4";
      
      # Relay all mail directly to MailerSend (replaces msmtp)
      relayhost = ["[mail.smtp2go.com]:587"];
      
      # SASL authentication for Postfix to authenticate TO MailerSend
      smtp_sasl_auth_enable = true;
      smtp_sasl_security_options = "noanonymous";
      smtp_sasl_password_maps = "texthash:${config.sops.secrets."postfix_sasl_passwords".path}";
      smtp_tls_security_level = "encrypt";
      smtp_tls_wrappermode = false;
      
      # Security: only accept mail from localhost, no auth required from clients
      smtpd_relay_restrictions = [
        "permit_mynetworks"
        "reject_unauth_destination"
      ];
      mynetworks = ["127.0.0.0/8"];
      
      # Disable SMTP server authentication (clients don't need to auth to us)
      smtpd_sasl_auth_enable = false;
      
      # Disable local delivery
      mydestination = "";
      local_recipient_maps = "";
      local_transport = "error:local mail delivery is disabled";
      
      myorigin = "qdice.wtf";

      # Simple configuration
      compatibility_level = "3.6";
    };
  };

  # ACME cert for MQTT TLS
  security.acme = {
    acceptTerms = true;
    defaults.email = "gipsy@qdice.wtf";
    certs."mqtt.qdice.wtf" = {
      dnsProvider = "porkbun";
      environmentFile = config.sops.secrets.porkbun_secret.path;
      group = "mosquitto";
      reloadServices = [ "mosquitto" ];
    };
  };

  # Ensure mosquitto waits for cert on first boot
  systemd.services.mosquitto = {
    after = [ "acme-mqtt.qdice.wtf.service" ];
    wants = [ "acme-mqtt.qdice.wtf.service" ];
  };

  services.mosquitto = {
    enable = true;
    listeners = [
      # TLS listener for external connections
      {
        port = 8883;
        settings = {
          # certfile = "/var/lib/acme/mqtt.qdice.wtf/cert.pem";
          certfile = "/var/lib/acme/mqtt.qdice.wtf/fullchain.pem";
          keyfile = "/var/lib/acme/mqtt.qdice.wtf/key.pem";
          cafile = "/var/lib/acme/mqtt.qdice.wtf/chain.pem";
          # tls_version = "tlsv1.2";
          # ciphers = "TLS_AES_128_GCM_SHA256";
          "ciphers_tls1.3" = "TLS_AES_128_GCM_SHA256";
        };
        users.meshdev = {
          passwordFile = config.sops.secrets.mosquitto-password.path;
          acl = [ "readwrite msh/EU_868/#" ];
        };
        settings.allow_anonymous = false;
      }
      # Local plaintext listener for meshstellar/internal services
      {
        port = 1883;
        address = "127.0.0.1";
        users.meshdev = {
          passwordFile = config.sops.secrets.mosquitto-password.path;
          acl = [ "read msh/EU_868/#" ];
        };
        settings.allow_anonymous = false;
      }
    ];

    bridges.meshtastic_es = {
      addresses = [{ address = "mqtt.meshtastic.es"; port = 1883; }];
      topics = [
        "msh/EU_868/# out 0"
        # "msh/EU_868/2/e/Canarias/# in 0"
      ];
      settings = {
        cleansession = false;
        notifications = false;
        bridge_protocol_version = "mqttv50";
        remote_username = "meshdev";
        remote_password = "large4cats";  # public creds, fine as plaintext
        restart_timeout = 7200; # 2hrs
        keepalive_interval = 15;
        remote_clientid = "mesh.qdice.wtf";
      };
    };
    bridges.meshtastic_org = {
      addresses = [{ address = "mqtt.meshtastic.org"; port = 1883; }];
      topics = [
        "msh/EU_868/# out 0"
      ];
      settings = {
        cleansession = true;
        notifications = false;
        bridge_protocol_version = "mqttv311";
        remote_username = "meshdev";
        remote_password = "large4cats";
      };
    };
  };

  services.potato-mesh = {
    enable = false;
    apiTokenFile = config.sops.secrets.potato-mesh.path;
    instanceDomain = "https://mesh.qdice.wtf";
    siteName = "LZ Mesh";
    contactLink = "#lzmesh:qdice.wtf";
    mapCenter = "28.96,-13.56";
    frequency = "868MHz";
    ingestor = {
      enable = true;
      connection = "192.168.10.75:4403";
    };
  };

  services.meshstellar = {
    enable = true;
    environmentFile = config.sops.secrets.meshstellar-env.path;
    settings = {
      mqtt_host = "127.0.0.1";
      mqtt_username = "meshdev";
      mqtt_topic = "msh/EU_868/#";
      only_rf_packets = true;
    };
  };

  services.mealie = {
    enable = true;
    credentialsFile = config.sops.secrets.mealie.path;
  };

  systemd.services.mealie.serviceConfig = {
    DynamicUser = lib.mkForce false;
    User = "mealie";
    Group = "mealie";
  };

  # DDNS using ddns-updater (Porkbun-recommended client)
  systemd.services.ddns-updater = {
    description = "DDNS Updater";
    after = [ "network-online.target" "sops-nix.service" ];
    wants = [ "network-online.target" "sops-nix.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.ddns-updater}/bin/ddns-updater";
      Environment = [
        "CONFIG_FILEPATH=${config.sops.secrets.ddns-updater.path}"
        "PERIOD=5m"
        "DATADIR=/var/lib/ddns-updater"
        "RESOLVER_ADDRESS=1.1.1.1:53"
      ];
      StateDirectory = "ddns-updater";
      WorkingDirectory = "/var/lib/ddns-updater";
    };
  };

  services.vaultwarden = {
    enable = true;
    package = pkgs-unstable.pkgs.vaultwarden;
    backupDir = "/var/lib/vaultwarden";  # backup!
    config = {
      DOMAIN = "https://vault.qdice.wtf";
      SIGNUPS_ALLOWED = false; # only enable for initial signup

      ROCKET_ADDRESS = "127.0.0.1";
      ROCKET_PORT = 8222;
    };
  };

  system.stateVersion = "23.11";
}
