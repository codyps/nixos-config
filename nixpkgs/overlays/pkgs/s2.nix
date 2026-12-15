{ buildGoModule
, lib
, fetchFromGitHub
}:

buildGoModule rec {
  pname = "s2";
  version = "1.21.0";

  src = fetchFromGitHub {
    owner = "klauspost";
    repo = "compress";
    rev = "v${version}";
    sha256 = "sha256-TYTFuAKzDj/yz4jKOAhjuJBXz36BxHn5BTvlCIKUSus=";
  };

  vendorHash = null;

  subPackages = [ "s2/cmd/s2c" "s2/cmd/s2d" ];

  ldflags = [ "-s" "-w" ];

  meta = with lib; {
    description = "Go assembler formatter";
    mainProgram = "s2d";
    homepage = "https://github.com/klauspost/compress";
    changelog = "https://github.com/klauspost/compress/releases/tag/${src.rev}";
    license = licenses.mit;
    maintainers = with maintainers; [ kalbasit ];
  };
}
