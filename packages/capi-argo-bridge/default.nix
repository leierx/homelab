{
  lib,
  buildGoModule,
  dockerTools,
}:
let
  capi-argo-bridge = buildGoModule {
    pname = "capi-argo-bridge";
    version = "0.1.0";
    src = lib.cleanSourceWith {
      src = ./.;
      filter =
        path: type:
        let
          baseName = baseNameOf (toString path);
        in
        baseName != "default.nix";
    };
    vendorHash = "sha256-SfC/OMWiM46dz9Yl2+fMB2fplFD0MPeSIE4kHleLa7w=";
    env.CGO_ENABLED = 0;
    ldflags = [
      "-s"
      "-w"
    ];
    passthru.image = image;
    meta.mainProgram = "capi-argo-bridge";
  };

  image = dockerTools.buildLayeredImage {
    name = "ghcr.io/leierx/capi-argo-bridge";
    # copy out of /nix/store so Tetragon's host-runc exemption doesn't skip this container
    extraCommands = ''
      install -Dm0555 ${lib.getExe capi-argo-bridge} bin/capi-argo-bridge
    '';
    config = {
      Labels = {
        "org.opencontainers.image.source" = "https://github.com/leierx/homelab";
      };
      Entrypoint = [ "/bin/capi-argo-bridge" ];
      User = "65532:65532";
    };
  };
in
capi-argo-bridge
