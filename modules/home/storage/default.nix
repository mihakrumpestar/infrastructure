{
  home,
  sopsFile,
  ...
}:
{
  home.storage = {
    includes = [
      home.storage-bisync
      home.storage-mount
    ];
    homeManager =
      {
        config,
        ...
      }:
      {
        # Shared by bisync and the default mount template.
        sops.secrets.rclone_conf = {
          sopsFile = sopsFile "krumpy-miha";
          key = "krumpy-miha/rclone_conf";
          path = "${config.xdg.configHome}/rclone/rclone.conf";
        };
      };
  };
}
