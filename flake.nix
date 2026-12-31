{
  description = "Buildbox: declarative CI/CD + dev machines (Fedora Atomic + Determinate Nix, Apple Silicon macOS runner, devcontainer)";

  inputs = {
    # One stable channel for every machine. `nixpkgs-YY.MM` is the release channel
    # Hydra gates on both Linux and Darwin builds (unlike `nixos-*`, which only
    # waits for NixOS tests), so the Mac never lands on an uncached revision.
    # Bumps arrive as reviewed PRs from .github/workflows/update-flake-lock.yml.
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.11";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      nix-darwin,
    }:
    let
      inherit (nixpkgs) lib;
      inventory = import ./nix/inventory.nix;

      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems =
        f: lib.genAttrs supportedSystems (system: f system nixpkgs.legacyPackages.${system});

      overlay = import ./nix/pkgs/overlay.nix;
      # Unfree packages are opted in by name only (Anthropic's Claude Desktop binary).
      nixpkgsConfig.allowUnfreePredicate =
        pkg:
        builtins.elem (lib.getName pkg) [
          "claude-desktop"
          "claude-desktop-unwrapped"
        ];
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ overlay ];
          config = nixpkgsConfig;
        };

      # Inventory runners run as `ciUser` unless they set `user`.
      runnersFor =
        host: username:
        lib.mapAttrs (_: r: removeAttrs r [ "user" ]) (
          lib.filterAttrs (_: r: (r.user or host.ciUser) == username) host.runners
        );
      runnerUsers = host: lib.unique (map (r: r.user or host.ciUser) (lib.attrValues host.runners));

      homeModules = ./nix/modules/home;

      # Standalone Home Manager (Fedora: Home Manager is the only Nix-native way to
      # own a user's services on a non-NixOS host).
      mkHome =
        {
          system,
          username,
          profile,
          runners ? { },
          runnerSlice ? { },
          extraModules ? [ ],
        }:
        home-manager.lib.homeManagerConfiguration {
          pkgs = pkgsFor system;
          modules = [
            homeModules
            {
              home = {
                inherit username;
                homeDirectory = if lib.hasSuffix "darwin" system then "/Users/${username}" else "/home/${username}";
                stateVersion = "24.11";
              };
              programs.home-manager.enable = true;
              buildbox.profile = profile;
              buildbox.ciRunner = lib.mkIf (runners != { }) {
                enable = true;
                inherit runners;
                slice = runnerSlice;
              };
            }
          ]
          ++ extraModules;
        };

      # The Fedora /etc layer: plain Nix module, rendered to a file tree and applied
      # by `nix run .#host-switch` (see nix/modules/host/default.nix for why this is
      # not system-manager).
      mkFedoraHost =
        host:
        lib.evalModules {
          specialArgs.pkgs = pkgsFor host.system;
          modules = [
            ./nix/modules/host
            {
              buildbox.host = {
                inherit (host) workload;
                lingerUsers = lib.unique ([ host.ciUser ] ++ runnerUsers host);
                kernelModules = host.kernelModules or [ ];
                pangolinClient.enable = host.pangolinClient or false;
                pangolinClient.credentialsFromUser = if host.pangolinClient or false then host.user else null;
                kvmUsers = host.kvmUsers or [ ];
                logitech.enable = host.logitech or false;
                nix = {
                  trustedUsers = [
                    "root"
                    host.user
                  ];
                }
                // lib.optionalAttrs (host ? nixMinFree) { minFree = host.nixMinFree; }
                // lib.optionalAttrs (host ? nixMaxFree) { maxFree = host.nixMaxFree; };
              };
            }
          ];
        };

      fedoraHost = mkFedoraHost inventory.fedora;

      mkDarwin =
        host:
        nix-darwin.lib.darwinSystem {
          specialArgs = { inherit host; };
          modules = [
            {
              nixpkgs.overlays = [ overlay ];
            }
            ./nix/modules/darwin
            ./nix/hosts/mac-mini.nix
            home-manager.darwinModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                sharedModules = [
                  homeModules
                  {
                    home.stateVersion = "24.11";
                    programs.home-manager.enable = true;
                  }
                ];
                users =
                  lib.genAttrs
                    (lib.unique (
                      [
                        host.user
                        host.ciUser
                      ]
                      ++ runnerUsers host
                    ))
                    (
                      u:
                      let
                        runners = runnersFor host u;
                      in
                      {
                        buildbox.profile = if u == host.ciUser then "ci-runner" else "workstation";
                        buildbox.ciRunner = lib.mkIf (runners != { }) {
                          enable = true;
                          inherit runners;
                        };
                      }
                    );
              };
            }
          ];
        };
    in
    {
      overlays.default = overlay;
      homeModules.default = homeModules;
      darwinModules.default = ./nix/modules/darwin;
      lib = {
        inherit
          inventory
          mkHome
          mkDarwin
          mkFedoraHost
          ;
      };

      packages = forAllSystems (
        system: _:
        let
          pkgs = pkgsFor system;
        in
        {
          inherit (pkgs)
            filebrowser-quantum
            fosrl-newt
            ci-tools
            ai-session
            ;
          # Same Home Manager revision as flake.lock: `nix run .#home-manager -- switch --flake .#<user>@<host>`
          home-manager = home-manager.packages.${system}.home-manager;
          # direnv + nix-direnv pinned by flake.lock, consumed by the devcontainer
          devcontainer-tools = pkgs.buildEnv {
            name = "buildbox-devcontainer-tools";
            paths = [
              pkgs.direnv
              pkgs.nix-direnv
            ];
          };
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # `nix profile add .#claude-desktop` without Home Manager (plan 6)
          inherit (pkgs) claude-desktop;
        }
        // lib.optionalAttrs (system == inventory.fedora.system) {
          host-switch = fedoraHost.config.build.switch;
          host-etc = fedoraHost.config.build.etc;
        }
      );

      apps = lib.genAttrs [ inventory.fedora.system ] (system: {
        host-switch = {
          type = "app";
          program = lib.getExe self.packages.${system}.host-switch;
          meta.description = "Apply the declarative Fedora /etc layer (records /etc/.git snapshots)";
        };
      });

      devShells = forAllSystems (system: _: import ./nix/devshells.nix { pkgs = pkgsFor system; });

      homeConfigurations = {
        "${inventory.fedora.user}@${inventory.fedora.hostname}" = mkHome {
          inherit (inventory.fedora) system;
          username = inventory.fedora.user;
          profile = "workstation";
          runners = runnersFor inventory.fedora inventory.fedora.user;
          runnerSlice = inventory.fedora.runnerSlice or { };
          extraModules = [
            {
              buildbox.workstation = {
                claudeDesktop.enable = inventory.fedora.claudeDesktop or false;
                logitech.enable = inventory.fedora.logitech or false;
              };
            }
          ];
        };
        "${inventory.fedora.ciUser}@${inventory.fedora.hostname}" = mkHome {
          inherit (inventory.fedora) system;
          username = inventory.fedora.ciUser;
          profile = "ci-runner";
          runners = runnersFor inventory.fedora inventory.fedora.ciUser;
        };
      };

      darwinConfigurations.${inventory.mac.hostname} = mkDarwin inventory.mac;

      checks = forAllSystems (
        system: pkgs:
        let
          shells = self.devShells.${system};
        in
        {
          devshell-default = shells.default;
          ci-tools = self.packages.${system}.ci-tools;
          shellcheck = import ./nix/tests/shellcheck.nix {
            inherit pkgs;
            src = self;
          };
          # Exercises the runner module with a real runner definition
          ci-runner-module =
            (mkHome {
              inherit system;
              username = "ci";
              profile = "ci-runner";
              runners.example = {
                url = "https://github.com/example/example";
                labels = [ "buildbox-test" ];
              };
            }).activationPackage;
        }
        // lib.optionalAttrs (system == inventory.fedora.system) {
          host-etc = self.packages.${system}.host-etc;
          host-switch = self.packages.${system}.host-switch;
          home-fedora-user =
            self.homeConfigurations."${inventory.fedora.user}@${inventory.fedora.hostname}".activationPackage;
          home-fedora-ci =
            self.homeConfigurations."${inventory.fedora.ciUser}@${inventory.fedora.hostname}".activationPackage;
        }
        // lib.optionalAttrs (system == inventory.mac.system) {
          devshell-apple = shells.apple;
          darwin-mac = self.darwinConfigurations.${inventory.mac.hostname}.system;
        }
      );

      formatter = forAllSystems (_: pkgs: pkgs.nixfmt);
    };
}
