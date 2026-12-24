# shellcheck shell=bash
# =============================================================================
#  47-deploy - web apps from GitHub (self-hosted runner -> --deploy <app>),
#              online via Cloudflare Tunnel (public) or Tailscale (private)
#  config.sh  paths, app settings, names, masking
# =============================================================================
source_module_files "$(dirname "${BASH_SOURCE[0]}")"

dp_menu() { ui_msg "Deploy" "Coming soon"; }

register_module "Deploy" "web apps from GitHub, online via Cloudflare or Tailscale" dp_menu
