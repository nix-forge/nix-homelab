# Loopback, or the host link of the VPN namespace for a confined application.
config: application:
if application.vpn.enable then config.homelab.vpn.namespace.bindAddress else "127.0.0.1"
