# Na máquina servidora (apps Hydra) — <iface-ethernet> confirmado
sudo nmcli con add type ethernet ifname <iface-ethernet> con-name lan-teste \
  ipv4.addresses 10.0.0.1/24 \
  ipv4.method manual
sudo nmcli con up lan-teste

# Desligar Wi-Fi para eliminar ambiguidade de rota durante o teste
nmcli radio wifi off