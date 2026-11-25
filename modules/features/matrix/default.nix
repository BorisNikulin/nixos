{ self, inputs, ... }: {
  flake.nixosModules.matrixHomeServer =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      cfg = config.services.matrix;
      keyFile = "/run/livekit.key";
      livekitSettings = config.services.livekit.settings;

      matrixServerConfig = {
        "m.server" = "matrix.${cfg.domain}:443";
      };
      matrixClientConfig = {
        "m.homeserver" = {
          base_url = "https://matrix.${cfg.domain}";
        };
        "org.matrix.msc4143.rtc_foci" = [
          {
            type = "livekit";
            livekit_service_url = "https://livekit.${cfg.domain}";
          }
        ];
      };
    in
    {
      options = {
        services.matrix = {
          domain = lib.mkOption {
            default = config.domain;
            type = lib.types.str;
          };

        };
      };

      config = {
        security.acme = {
          certs."matrix.${cfg.domain}" = {
            domain = "matrix.${cfg.domain}";
          };
        };

        services.caddy = {
          virtualHosts."${cfg.domain}" = {
            useACMEHost = config.certs.wildcard.acmeHost;
            extraConfig = ''
              handle /.well-known/matrix/server {
                respond `${builtins.toJSON matrixServerConfig}`
                header Content-Type application/json
              }

              handle /.well-known/matrix/client {
                respond `${builtins.toJSON matrixClientConfig}`
                header Content-Type application/json
                header Access-Control-Allow-Origin *
              }

              log_skip /.well-known*
            '';
          };

          virtualHosts."matrix.${cfg.domain}" = {
            useACMEHost = "matrix.${cfg.domain}";
            extraConfig = ''
              reverse_proxy http://localhost:6167
            '';
          };

          virtualHosts."livekit.${cfg.domain}" = {
            useACMEHost = config.certs.wildcard.acmeHost;
            extraConfig = ''
              @lk-jwt-service path /sfu/get* /healthz* /get_token*
              route @lk-jwt-service {
                  reverse_proxy http://localhost:${toString config.services.lk-jwt-service.port}
              }

              reverse_proxy http://localhost:${toString config.services.livekit.settings.port}
            '';
          };
        };

        services.matrix-continuwuity = {
          enable = true;
          settings = {
            global = {
              server_name = cfg.domain;
              allow_registration = false;
              allow_encryption = true;
              allow_federation = true;
              trusted_servers = [ "matrix.org" ];

              matrix_rtc = {
                foci = matrixClientConfig."org.matrix.msc4143.rtc_foci";
              };

              # 5GiB
              max_request_size = 5368709120;
              # also allow sub domains
              url_preview_check_root_domain = true;
              url_preview_domain_explicit_allowlist = [
                cfg.domain
                "google.com"
                "youtube.com"
                "youtu.be"
                "imgur.com"
                "puush.me"
                "amazon.com"
                "x.com"
                "reddit.com"
                "stackoverflow.com"
                "stackexchange.com"
                "superuser.com"
                "github.com"
                "gitlab.com"
                "wikipedia.org"
                "nixos.org"
                "nixos.wiki"
                "archlinux.org"
                "xkcd.com"
                "duckduckgo.com"
                "microsoft.com"
                "cppreference.com"
                "man7.org"
                "matrix.org"
                "continuwuity.org"
              ];
            };
          };
        };

        services.livekit = {
          enable = true;

          openFirewall = true;
          inherit keyFile;
          settings = {
            room.auto_create = false;

            rtc = {
              tcp_port = 7881; # default
              port_range_start = 50000;
              port_range_end = 50100;
            };

            turn = {
              enabled = true;
              udp_port = 3478;

              relay_range_start = 50300;
              relay_range_end = 50400;
            };
          };
        };

        # livekit.enablefirewall only opens the settings.port port.
        # Make sure these ports are publically reachable
        networking.firewall = {
          allowedTCPPorts = [ livekitSettings.rtc.tcp_port ];
          allowedUDPPorts = [ livekitSettings.turn.udp_port ];
          allowedUDPPortRanges = [
            {
              from = livekitSettings.turn.relay_range_start;
              to = livekitSettings.turn.relay_range_end;
            }
          ];
        };

        services.lk-jwt-service = {
          enable = true;

          livekitUrl = "wss://livekit.${cfg.domain}";
          inherit keyFile;
        };
        # Comma-separated homeservers that get full tokens (can publish media).
        # Users from other servers join subscribe-only (listen-only calls).
        # "*" or unset grants full access to everyone.
        systemd.services.lk-jwt-service.environment.LIVEKIT_FULL_ACCESS_HOMESERVERS =
          lib.concatStringsSep ","
            [ cfg.domain ];

        # Generate the key when needed.
        # See generated file for use with cli.
        # Format is keyName: keySecret.
        systemd.services.livekit-key = {
          before = [
            config.systemd.services.lk-jwt-service.name
            config.systemd.services.livekit.name
          ];
          wantedBy = [ "multi-user.target" ];

          path = with pkgs; [
            livekit
            coreutils
            gawk
          ];
          script = ''
            echo "Key missing, generating key"
            echo "lk-jwt-service: $(livekit-server generate-keys | tail -1 | awk '{print $3}')" > "${keyFile}"
          '';

          serviceConfig.Type = "oneshot";
          unitConfig.ConditionPathExists = "!${keyFile}";
        };
      };
    };
}
