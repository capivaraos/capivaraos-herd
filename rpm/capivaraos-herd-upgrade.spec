# capivaraos-herd-upgrade — in-place server version upgrade
#
# Ships the `herd-upgrade` tool, an auditable wrapper around
# `dnf5 system-upgrade` (offline transaction at reboot) for the headless
# server: a pre-flight check that FAILS CLOSED (it refuses while the signed
# Herd repository does not exist for the target release, unless run with
# --allow-missing-herd-repo), download and reboot as SEPARATE, explicit steps.
# No snapshot is taken; with the root on LVM it prints an optional manual
# snapshot command.
#
# Complements the signed repository and automatic updates: besides receiving
# continuous fixes, an installed Herd can move to the NEXT VERSION without
# reinstalling.
#
# The `system-upgrade` subcommand is built into dnf5 core on Fedora 44 and
# later (there is no separate plugin package), so the only dependency is dnf5.

Name:           capivaraos-herd-upgrade
Version:        2.0.0
# ".herd" suffix: same convention as the other spins (avoids NEVRA collisions
# in a shared ~/rpmbuild).
Release:        3%{?dist}.herd
Summary:        Upgrade de versão in-place (dnf5 system-upgrade) do CapivaraOS Herd

License:        GPL-3.0-or-later
URL:            https://capivaraos.org
BuildArch:      noarch

Source0:        herd-upgrade

# The system-upgrade command is built into dnf5 core (Fedora 44 and later).
Requires:       dnf5
# Makes sure the signed .repo and the public keys are present: without them
# the pre-flight check cannot confirm the Herd repository for the target.
Requires:       capivaraos-herd-repos

Provides:       system-version-upgrade = %{version}-%{release}

%description
Ferramenta `herd-upgrade` do CapivaraOS Herd Community: sobe o servidor para a
próxima versão SEM formatar, usando a transação offline do dnf5
(`dnf5 system-upgrade`). Segue a marca de auditabilidade: por padrão só faz
verificação (pré-voo); baixar e reiniciar são passos explícitos e separados; o
pré-voo FALHA FECHADA se o repositório assinado do Herd ainda não existir para a
versão de destino (para não deixar os pacotes do Herd para trás). Se a raiz
estiver em LVM, o pré-voo mostra o comando para criar um snapshot manual antes
do download; em qualquer caso, faça backup antes do upgrade.
O repositório do Herd é configurado com gpgcheck e repo_gpgcheck.

%install
install -D -m 0755 %{SOURCE0} %{buildroot}%{_bindir}/herd-upgrade

%files
%{_bindir}/herd-upgrade

%changelog
* Thu Dec 10 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 2.0.0-3.herd
- The pre-flight check detects a root on LVM without root privileges; as a
  normal user it reported an LVM root as not LVM.
- The automatic Snapper snapshot on a btrfs root is removed; recovery is from
  backup. --no-snapshot is still accepted.
- The optional LVM snapshot command uses the free space of the volume group
  (-l 100%%FREE, which fits the default ISO layout), is advised
  after the download and before the reboot, and comes with the lvremove
  command to run after a successful upgrade.

* Wed Nov 18 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 2.0.0-2.herd
- Package description and changelog text revised. No functional change.

* Tue Nov 17 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 2.0.0-1.herd
- Herd 2.0.0 release. No functional change.

* Thu Nov 12 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 2.0.0-0.2.alpha1.herd
- Rebuild from the current sources. No functional change.

* Mon Sep 21 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 2.0.0-0.1.alpha1.herd
- Geração 2.x (Fedora 45): bump de versão; o destino vem de --releasever /
  atual+1.

* Mon Aug 31 2026 CapivaraOS <capivaraos-bot@users.noreply.github.com> - 1.0.0-1.herd
- Pacote inicial de upgrade de versão in-place: ferramenta
  `herd-upgrade`, invólucro auditável do dnf5 system-upgrade (download + reboot
  offline). Pré-voo com falha fechada quando o repo assinado do Herd não existe
  na versão de destino; destino derivado de `rpm -E %%fedora` (atual+1) ou --to N;
  snapshot pré-upgrade via snapper quando disponível (LVM é reportado). Requires
  dnf5 + capivaraos-herd-repos.
