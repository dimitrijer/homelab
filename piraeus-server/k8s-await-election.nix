# Runs a command once this pod holds a Kubernetes Lease (LINSTOR controller
# leader election); just executes it when K8S_AWAIT_ELECTION_ENABLED is unset.
{ lib, buildGoModule, fetchgit }:

buildGoModule rec {
  pname = "k8s-await-election";
  version = "0.5.1";

  src = fetchgit {
    url = "https://github.com/LINBIT/k8s-await-election.git";
    rev = "v${version}";
    hash = "sha256-Fqduh83w1ZKR9ABSiGg+d1B79efIY1ZcKIM+Qjbbnhg=";
  };

  vendorHash = "sha256-IM/WimoeTRBOfZ3iBtRwHHXBTHZgy2nQh5VNq1mTc08=";

  env.CGO_ENABLED = 0;
  ldflags = [ "-s" "-w" "-X main.Version=v${version}" ];

  meta = {
    description = "Kubernetes leader election as a command wrapper";
    homepage = "https://github.com/LINBIT/k8s-await-election";
    license = lib.licenses.asl20;
    mainProgram = "k8s-await-election";
  };
}
