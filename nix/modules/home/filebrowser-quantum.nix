{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.buildbox.services.filebrowserQuantum;
  isDarwin = pkgs.stdenv.hostPlatform.isDarwin;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;

  yamlFormat = pkgs.formats.yaml { };
  configPath = "${config.xdg.configHome}/filebrowser/config.yaml";
  logDir = "${config.home.homeDirectory}/Library/Logs/buildbox";

  defaultHiddenFolders = [
    ".git"
    "node_modules"
    "target"
    ".venv"
    "__pycache__"
    ".direnv"
    ".toolchains"
    ".dart_tool"
    ".secrets"
    ".ssh"
    ".gnupg"
  ];

  defaultHiddenFiles = [
    ".env"
    ".netrc"
    ".npmrc"
    ".pypirc"
    "id_rsa"
    "id_ed25519"
    "id_ecdsa"
  ];

  defaultHiddenSuffixes = [
    ".pem"
    ".key"
    ".p12"
    ".pfx"
    ".p8"
    ".priv"
    ".mobileprovision"
    ".keychain-db"
  ];

  defaultSources = [
    {
      path = "${config.home.homeDirectory}/Documents/dev";
      name = "dev";
      config = {
        defaultEnabled = true;
        defaultUserScope = "/";
        defaultPermissions = {
          view = true;
          download = true;
          modify = true;
          create = true;
          delete = true;
        };
        rules =
          map (folderName: {
            inherit folderName;
            viewable = false;
          }) defaultHiddenFolders
          # Secrets that commonly sit inside project checkouts never show up in
          # the phone UI, search index or WebDAV listings.
          ++ map (fileName: {
            inherit fileName;
            viewable = false;
          }) defaultHiddenFiles
          ++ map (fileStartsWith: {
            inherit fileStartsWith;
            viewable = false;
          }) [ ".env." ]
          ++ map (fileEndsWith: {
            inherit fileEndsWith;
            viewable = false;
          }) defaultHiddenSuffixes;
      };
    }
  ];

  baseSettings = {
    http = {
      inherit (cfg)
        port
        listen
        baseURL
        disableWebDAV
        trustProxyHeaders
        ;
      # Newt runs on the same host and forwards to 127.0.0.1, so only loopback
      # is trusted for X-Forwarded-* headers.
      trustedProxies = [
        "127.0.0.1/32"
        "::1/128"
      ];
    };
    server = {
      database = {
        path = "${cfg.dataDir}/database.sqlite";
      };
      cacheDir = "${cfg.dataDir}/tmp";
      cacheDirCleanup = true;
      sources = cfg.sources;
    };
    auth = {
      methods = {
        password = {
          enabled = true;
          minLength = cfg.passwordMinLength;
        };
      };
    };
    userDefaults = {
      ui = {
        darkMode = true;
        locale = "en";
      };
      account = {
        permissions = {
          admin = false;
          api = true;
          share = true;
          realtime = true;
        };
      };
    };
    frontend = {
      name = cfg.frontendName;
    };
  };

  settings = lib.recursiveUpdate baseSettings cfg.extraSettings;

  serviceRunner = pkgs.writeShellScriptBin "filebrowser-quantum-service" ''
    set -euo pipefail
    mkdir -p "${cfg.dataDir}/tmp"
    exec ${lib.getExe cfg.package} -c "${configPath}"
  '';
in
{
  options.buildbox.services.filebrowserQuantum = {
    enable = lib.mkEnableOption "FileBrowser Quantum web UI and WebDAV server";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.filebrowser-quantum;
      defaultText = lib.literalExpression "pkgs.filebrowser-quantum";
      description = "The FileBrowser Quantum package to run.";
    };

    listen = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "IP address FileBrowser Quantum binds to.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "HTTP port FileBrowser Quantum listens on.";
    };

    baseURL = lib.mkOption {
      type = lib.types.str;
      default = "/";
      description = "Base URL path for FileBrowser Quantum.";
    };

    disableWebDAV = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Disable the built-in WebDAV server.";
    };

    trustProxyHeaders = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Trust X-Forwarded-* headers from local reverse proxies.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.dataHome}/filebrowser/data";
      description = "Directory for SQLite database and temporary cache.";
    };

    sources = lib.mkOption {
      type = lib.types.listOf yamlFormat.type;
      default = defaultSources;
      description = "Configured FileBrowser Quantum directory sources.";
    };

    passwordMinLength = lib.mkOption {
      type = lib.types.int;
      default = 12;
      description = "Minimum password length for password-authenticated users.";
    };

    frontendName = lib.mkOption {
      type = lib.types.str;
      default = "Dev Files";
      description = "Display name shown in the FileBrowser Quantum UI.";
    };

    extraSettings = lib.mkOption {
      type = yamlFormat.type;
      default = { };
      description = "Additional settings deep-merged into config.yaml.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    xdg.configFile."filebrowser/config.yaml".source =
      yamlFormat.generate "filebrowser-config.yaml" settings;

    home.activation.ensureFilebrowserDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      run mkdir -p "${cfg.dataDir}/tmp"
      ${lib.optionalString isDarwin ''run mkdir -p "${logDir}"''}
    '';

    launchd.agents.filebrowser-quantum = lib.mkIf isDarwin {
      enable = true;
      config = {
        ProgramArguments = [ "${serviceRunner}/bin/filebrowser-quantum-service" ];
        RunAtLoad = true;
        KeepAlive = true;
        ProcessType = "Background";
        StandardOutPath = "${logDir}/filebrowser-quantum.stdout.log";
        StandardErrorPath = "${logDir}/filebrowser-quantum.stderr.log";
      };
    };

    systemd.user.services.filebrowser-quantum = lib.mkIf isLinux {
      Unit = {
        Description = "FileBrowser Quantum (Web UI + WebDAV)";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
      };
      Service = {
        ExecStart = "${serviceRunner}/bin/filebrowser-quantum-service";
        Restart = "always";
        RestartSec = 5;
        NoNewPrivileges = true;
        UMask = "0077";
      };
      Install = {
        WantedBy = [ "default.target" ];
      };
    };
  };
}
