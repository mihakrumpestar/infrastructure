{
  sopsFile,
  ...
}:
{
  home.storage = {
    homeManager =
      {
        config,
        lib,
        ...
      }:
      {
        imports = [ ./_manager.nix ];

        programs.rclone-manager = {
          enable = true;
          isolateKeyring = true;
          autoStart = true;
          configPath = config.sops.secrets.rclone_conf.path;
          remotes.nextcloud-personal = {
            mount = {
              enable = true;
              mountPoint = "mnt/nextcloud-personal";
              autoStart = true;
              readOnly = false;
              allowOther = true;
              vfsCacheMode = "full";
              vfsCacheMaxSize = "2G";
            };
            bisync.Documents = {
              remotePath = "private/Documents";
              localPath = "Documents";
              schedule = "*/15 * * * *";
              watch = true;
            };
            bisync.Sidebery = {
              remotePath = "private/Downloads/Sidebery";
              localPath = "Downloads/Sidebery";
              schedule = "3-59/15 * * * *";
              watch = true;
            };
          };
        };

        systemd.user.services.rclone-manager =
          lib.mkIf (config.programs.rclone-manager.enable && config.programs.rclone-manager.autoStart)
            {
              Unit.After = [ "sops-nix.service" ];
              Service.Environment = "PATH=/run/wrappers/bin:/run/current-system/sw/bin";
            };
        sops.secrets.rclone_conf = {
          sopsFile = sopsFile "krumpy-miha";
          key = "krumpy-miha/rclone_conf";
          path = "${config.xdg.configHome}/rclone/rclone.conf";
        };
      };
  };
}
