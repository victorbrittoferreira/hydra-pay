# 1) Confirmar se está na tomada e em modo de performance
# (bateria/economia de energia reduz clock silenciosamente)
sudo dnf install -y power-profiles-daemon
powerprofilesctl list
powerprofilesctl set performance
upower -i /org/freedesktop/UPower/devices/line_power_AC0 | grep online

# 2) Monitorar throttling térmico/de potência durante o teste
sudo dnf install -y lm_sensors turbostat
sudo sensors-detect --auto
watch -n1 sensors                    # rodar em um terminal separado durante o teste
sudo turbostat --interval 5          # mostra PkgWatt, Freq real por core, throttle events

# 3) Desligar swap durante a janela de teste (evita ruído de zram)
sudo swapoff -a
# depois do teste, se quiserem restaurar:
# sudo swapon -a

# 4) Tirar o ambiente gráfico do caminho
sudo systemctl isolate multi-user.target
# para voltar ao normal depois:
# sudo systemctl isolate graphical.target

# 5) Checar se o controlador cpuset está disponível (se não, documentem a limitação)
cat /sys/fs/cgroup/cgroup.controllers
cat /sys/fs/cgroup/cgroup.subtree_control
# se "cpuset" não aparecer na segunda saída, tentar habilitar:
echo "+cpuset" | sudo tee /sys/fs/cgroup/cgroup.subtree_control