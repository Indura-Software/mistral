# A fleet of one, set up as in examples/fleet: tests/default.nix installs it
# with disko, and vm.py then updates it over SSH with Colmena.
{
  inputs = {
    mistral.url = "path:../..";
    nixpkgs.follows = "mistral/nixpkgs";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, mistral, disko, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      hive = extra: pkgs.colmena.makeHive {
        meta.nixpkgs = pkgs;
        node = {
          imports = [ disko.nixosModules.disko mistral.nixosModules.default (mistral + "/tests/fleet/node.nix") extra ];
          deployment = { targetHost = "127.0.0.1"; targetPort = 2222; };
        };
      };
    in
    {
      # What Colmena deploys is one change ahead of what is installed.
      colmenaHive = hive { boot.kernelParams = [ "mistral.test=update" ]; };
      installed = (hive { }).nodes.node;
      # The same with another menu.
      other = (hive { boot.loader.mistral.interface.name = "OTHER"; }).nodes.node;
      disk = mistral.legacyPackages.x86_64-linux.tests.fleetDisk self.installed;
      # Everything vm.py needs, in one directory.
      packages.x86_64-linux.default = pkgs.runCommand "mistral-test-all" { } ''
        mkdir $out
        ln -s ${mistral.legacyPackages.x86_64-linux.tests.bundle}/* $out/
        ln -s ${self.disk} $out/fleet
        # Already built, so that the test only has to copy it.
        ln -s ${self.colmenaHive.nodes.node.config.system.build.toplevel} $out/update
        ln -s ${self.other.config.system.build.toplevel} $out/other
        ln -s ${self.installed.config.system.build.toplevel} $out/installed
      '';
    };
}
