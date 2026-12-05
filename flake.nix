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
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ overlay ];
        };

      homeModules = ./nix/modules/home;

      # Standalone Home Manager (Fedora: Home Manager is the only Nix-native way to
      # own a user's services on a non-NixOS host).
      mkHome =
        {
          system,
          username,
          profile,
          runners ? { },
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
              buildbox.ciRunner.runners = runners;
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
                lingerUsers = [ host.ciUser ];
                nix.trustedUsers = [
                  "root"
                  host.user
                ];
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
            { nixpkgs.overlays = [ overlay ]; }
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
                users.${host.user}.buildbox.profile = "workstation";
                users.${host.ciUser} = {
                  buildbox.profile = "ci-runner";
                  buildbox.ciRunner.runners = host.runners;
                };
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
        };
        "${inventory.fedora.ciUser}@${inventory.fedora.hostname}" = mkHome {
          inherit (inventory.fedora) system runners;
          username = inventory.fedora.ciUser;
          profile = "ci-runner";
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
