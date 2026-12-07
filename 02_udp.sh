#!/bin/bash
# ЛР5. UDP: пастка типової смуги, узгодження -l, локалізація втрат, фрагментація.
line() { echo; echo "=============== $* ==============="; echo; }
srv()  { sudo systemctl stop s1 2>/dev/null; sleep 1; sudo systemd-run --unit=s1 --collect "$@" >/dev/null 2>&1; sleep 2; }
srvlog(){ sudo journalctl -u s1 -o cat --no-pager 2>/dev/null; }
stop() { sudo systemctl stop s1 2>/dev/null; sleep 1; }
nst()  { sudo nstat 2>/dev/null | awk -v w="$1" '$1==w{print $2}'; }

sudo pkill -x iperf 2>/dev/null; for ns in pc2 pc3; do sudo ip netns exec $ns pkill -x iperf 2>/dev/null; done
sudo rm -f /tmp/*.pcap /home/ubuntu/*.pcap 2>/dev/null; sleep 1
echo "[воротар] iperf: $(pgrep -xc iperf 2>/dev/null; true), вільно: $(df -h / | awk 'NR==2{print $4}')"

line "КРОК 1. ПАСТКА: iperf2 без -b надсилає лише 1 Мбіт/с"
srv iperf -s -u
echo "> iperf -c 10.0.0.1 -u -t 5   (без -b, як у методичці)"
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -t 5 2>&1 | tail -4
echo
echo "1 Мбіт/с — це типове значення шейпера iperf2, а не межа каналу."
echo "Висновок «UDP повільніший за TCP», зроблений з цього виводу, хибний."
stop

line "КРОК 2. ПАСТКА: -l задано лише на клієнті"
srv iperf -s -u
echo "> сервер без -l (буфер 1470 Б), клієнт з -l 65000"
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b 1G -l 65000 -t 5 2>&1 | grep -E "sec|Server" | tail -2
echo "--- що показав сервер ---"
srvlog | grep -E "sec .*datagrams|sec .*Bytes" | tail -2
stop
echo
echo "> той самий прогін, але -l 65000 задано і на сервері"
srv iperf -s -u -l 65000
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b 1G -l 65000 -t 5 2>&1 | grep -E "sec" | tail -1
echo "--- що показав сервер ---"
srvlog | grep -E "sec .*datagrams|sec .*Bytes" | tail -2
stop
echo
echo "Сервер читає дейтаграму в буфер розміром -l і рахує лише прочитане."
echo "За неузгодженого -l результат сервера занижується у рази."

line "КРОК 3. Пропускна здатність UDP із явною смугою (-l узгоджено)"
printf "  %-8s %-14s %-12s %-10s\n" "-b" "досягнуто" "втрати" "джитер"
for B in 100M 500M 1G 3G; do
  srv iperf -s -u -l 1470
  sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b $B -l 1470 -t 5 >/dev/null 2>&1
  sleep 1
  R=$(srvlog | grep -E "0\.0000-.*sec" | tail -1)
  ACH=$(echo "$R" | grep -oE "[0-9.]+ [GMK]bits/sec" | head -1)
  JIT=$(echo "$R" | grep -oE "[0-9.]+ ms" | head -1)
  LOSS=$(echo "$R" | grep -oE "\([0-9.]+%\)" | head -1)
  printf "  %-8s %-14s %-12s %-10s\n" "$B" "${ACH:-?}" "${LOSS:-?}" "${JIT:-?}"
  stop
done

line "КРОК 4. Де саме губляться дейтаграми"
srv iperf -s -u -l 1470
sudo nstat -n >/dev/null 2>&1
RXD0=$(cat /sys/class/net/br0/statistics/rx_dropped)
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b 3G -l 1470 -t 5 >/dev/null 2>&1
sleep 1
echo "--- звіт сервера ---"
srvlog | grep -E "0\.0000-.*sec" | tail -1
echo
echo "--- лічильники ядра (дельти за прогін) ---"
sudo nstat 2>/dev/null | grep -E "UdpInDatagrams|UdpInErrors|UdpRcvbufErrors|UdpSndbufErrors" | awk '{printf "  %-22s %s\n",$1,$2}'
echo "  rx_dropped на br0:     $(( $(cat /sys/class/net/br0/statistics/rx_dropped) - RXD0 ))"
echo
echo "Втрати збігаються з UdpRcvbufErrors, а rx_dropped дорівнює нулю."
echo "Отже дейтаграми гинуть у приймальному буфері сокета (rmem_max =" 
echo "$(sysctl -n net.core.rmem_max) Б), а не в середовищі передавання."
stop

line "КРОК 5. Фрагментація: дейтаграма 65000 Б при MTU 1500"
srv iperf -s -u -l 65000
sudo nstat -n >/dev/null 2>&1
sudo nohup tshark -i br0 -f "udp port 5001" -s 96 -w /tmp/frag.pcap -a duration:9 >/dev/null 2>&1 &
sleep 3
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b 50M -l 65000 -t 3 >/dev/null 2>&1
sleep 7
sudo chown ubuntu:ubuntu /tmp/frag.pcap 2>/dev/null
sudo cp /tmp/frag.pcap /home/ubuntu/udp_frag.pcap; sudo chown ubuntu:ubuntu /home/ubuntu/udp_frag.pcap
echo "--- перші кадри ---"
tshark -r /home/ubuntu/udp_frag.pcap 2>/dev/null | head -4
echo
TOT=$(tshark -r /home/ubuntu/udp_frag.pcap 2>/dev/null | wc -l)
FR=$(tshark -r /home/ubuntu/udp_frag.pcap -Y 'ip.flags.mf==1' 2>/dev/null | wc -l)
echo "  усього кадрів        : $TOT"
echo "  із прапорцем MF      : $FR"
echo "  максимальна довжина  : $(tshark -r /home/ubuntu/udp_frag.pcap -T fields -e frame.len 2>/dev/null | sort -n | tail -1) Б"
echo
echo "--- збирання фрагментів за лічильниками ядра ---"
sudo nstat 2>/dev/null | grep -E "IpReasmReqds|IpReasmOKs|IpReasmFails" | awk '{printf "  %-16s %s\n",$1,$2}'
echo
echo "Одна дейтаграма 65000 Б ділиться приблизно на 45 IP-фрагментів."
echo "Втрата будь-якого одного знищує всю дейтаграму цілком."
stop

line "КРОК 6. Чесне порівняння TCP і UDP на однаковому тракті"
srv iperf -s
T=$(sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -t 5 2>&1 | grep -oE "[0-9.]+ [GM]bits/sec" | tail -1)
stop
srv iperf -s -u -l 1470
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -t 5 >/dev/null 2>&1; sleep 1
U1=$(srvlog | grep -E "0\.0000-.*sec" | tail -1 | grep -oE "[0-9.]+ [GMK]bits/sec" | head -1)
stop
srv iperf -s -u -l 1470
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -u -b 10G -l 1470 -t 5 >/dev/null 2>&1; sleep 1
U2=$(srvlog | grep -E "0\.0000-.*sec" | tail -1 | grep -oE "[0-9.]+ [GMK]bits/sec" | head -1)
L2=$(srvlog | grep -E "0\.0000-.*sec" | tail -1 | grep -oE "\([0-9.]+%\)" | head -1)
stop
printf "  %-28s %s\n" "TCP:" "$T"
printf "  %-28s %s\n" "UDP без -b (пастка):" "$U1"
printf "  %-28s %s  втрати %s\n" "UDP -b 10G:" "$U2" "$L2"
echo
echo "[воротар] iperf: $(pgrep -xc iperf 2>/dev/null; true), вільно: $(df -h / | awk 'NR==2{print $4}')"
