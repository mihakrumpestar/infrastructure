{ pkgs, lib }:
let
  # SMaLL-100 INT8, shared across all source languages. No model hub at runtime.
  revision = "3c5af8e17d5c4f35bda849b7ffceaa1dfc62eb84";
  files = {
    "config.json" = "sha256-cpAfvYq9iftc9KOI8m/GgfXExYoeGoizC4efEHJw5+4=";
    "model.bin" = "sha256-JOi1FyC3Jnz9j6rO3OUBKL8RxDJ/A5YypJTeteHEIfY=";
    "shared_vocabulary.json" = "sha256-GJFqxo+ayPvVJQymA9yzhhqshnKSTZOo2tyC6zFH+UE=";
    "sentencepiece.bpe.model" = "sha256-2PfHbtKl4IIr458KT5WlXrGcePRZPOYJ4u28KupNOAo=";
    LICENSE = "sha256-hKhLYvB+iQXAVLXC8xmlqAajx0QbYYaUTZxatDOpNLE=";
    NOTICE = "sha256-Y3eq21kMXg+MC7MvkviqbKTIuG56ztCoa9he0PuBk8c=";
  };
  model = pkgs.linkFarm "small100-ct2-int8" (
    lib.mapAttrs (
      name: hash:
      pkgs.fetchurl {
        inherit name hash;
        url = "https://huggingface.co/solavr/small100-ctranslate2-int8/resolve/${revision}/${name}";
      }
    ) files
  );
  python = pkgs.python3.withPackages (ps: [
    ps.ctranslate2
    ps.sentencepiece
  ]);
in
pkgs.writeShellScript "helium-translate" ''
  exec ${python}/bin/python3 -I ${./translate-host.py} ${model}
''
