# shellcheck shell=bash
# =============================================================================
#  Website - a private, view-only page about this server, through Tailscale
# =============================================================================

source_module_files "$(dirname "${BASH_SOURCE[0]}")"

register_module "Website" "See this server from your phone" website_menu
