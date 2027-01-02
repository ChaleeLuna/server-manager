# shellcheck shell=bash
# =============================================================================
#  47-deploy - web apps from GitHub (self-hosted runner -> --deploy <app>),
#              online via Cloudflare Tunnel (public) or Tailscale (private)
#  config.sh     paths, app settings, names, masking   compose.sh  override, checks
#  cloudflare.sh tunnel, routes, DNS, quick link       tailscale.sh serve
#  online.sh     online / offline, URL                 release.sh  releases, build, health
#  deploy.sh     deploy, rollback, lock, Telegram      runner.sh   GitHub runner, sudo rule
#  github.sh     GitHub API for Create app            create.sh    Create app
#  apps.sh       add / edit / remove apps              status.sh   list, state of an app
#  pick.sh       lists to choose from (repo, branch, service, port, domain)
#  sites.sh      several frontends in one app          env.sh      variables in .env
#  limits.sh     CPU and RAM limits per service
#  menu.sh       menus                                 help.sh     help
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"
register_module "Deploy" "web apps from GitHub: Cloudflare or Tailscale" dp_menu
