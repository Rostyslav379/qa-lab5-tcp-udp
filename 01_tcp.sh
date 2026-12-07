#!/bin/bash
# ЛР5. Середовище, порівняння трактів, базова лінія TCP, протокольна коректність.
line() { echo; echo "=============== $* ==============="; echo; }
bw() { grep -oE "[0-9.]+ [GM]bits/sec" | tail -1 | awk '{v=$1; if($2=="Mbits/sec") v=v/1000; printf "%.2f", v}'; }
med() { tr ' ' '\n' | grep -v '^$' | sort -n | awk '{a[NR]=$1} END{printf "%.2f", a[int((NR+1)/2)]}'; }
gate() { echo "  [воротар] iperf на qa-lab: $(pgrep -xc iperf 2>/dev/null || echo 0), вільно на /: $(df -h / | awk 'NR==2{print $4}')"; }
srv()  { sudo systemctl stop s1 2>/dev/null; sleep 1; sudo systemd-run --unit=s1 --collect "$@" >/dev/null 2>&1; sleep 2; }
srvlog(){ sudo journalctl -u s1 -o cat --no-pager 2>/dev/null; }
stop() { sudo systemctl stop s1 2>/dev/null; sleep 1; }

sudo pkill -x iperf 2>/dev/null; for ns in pc2 pc3; do sudo ip netns exec $ns pkill -x iperf 2>/dev/null; done
sudo rm -f /tmp/*.pcap /home/ubuntu/*.pcap 2>/dev/null; sleep 1

line "КРОК 1. Зафіксоване середовище"
printf "  %-16s %s\n" "ядро:" "$(uname -r) $(uname -m)"
printf "  %-16s %s\n" "vCPU / RAM:" "$(nproc) / $(free -m | awk 'NR==2{print $2" MB"}')"
printf "  %-16s %s\n" "MTU br0:" "$(cat /sys/class/net/br0/mtu)"
printf "  %-16s %s\n" "rmem_max:" "$(sysctl -n net.core.rmem_max) Б"
printf "  %-16s %s\n" "congestion:" "$(sysctl -n net.ipv4.tcp_congestion_control)"
printf "  %-16s %s\n" "iperf:" "$(iperf --version 2>&1 | head -1)"
gate

line "КРОК 2. ТРАКТ А — внутрішньоядерний (PC2 -> PC1 через veth/br0)"
srv iperf -s
A=""
for i in 1 2 3 4 5; do A="$A $(sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -t 5 2>&1 | bw)"; sleep 1; done
stop
echo "  виміри, Гбіт/с :$A"
echo "  медіана        : $(echo $A | med) Гбіт/с"

line "КРОК 3. ТРАКТ Б — опорний (PC1 -> qa-lab2, справжня віртуальна мережа)"
B=""
for i in 1 2 3 4 5; do B="$B $(timeout 25 iperf -c 192.168.252.9 -t 5 2>&1 | bw)"; sleep 1; done
echo "  виміри, Гбіт/с :$B"
echo "  медіана        : $(echo $B | med) Гбіт/с"
echo
echo "Різниця між трактами — властивість ШЛЯХУ, а не протоколу."
echo "veth-пара не має ані серіалізації, ані носія: це швидкість копіювання"
echo "між сокетами в межах одного ядра, а не вимірювання мережі."

line "КРОК 4. Протокольна коректність TCP (offload вимкнено)"
for i in veth-a0 br0; do sudo ethtool -K $i tso off gso off gro off 2>/dev/null; done
sudo ip netns exec pc2 ethtool -K veth-a1 tso off gso off gro off 2>/dev/null
srv iperf -s
sudo nohup tshark -i br0 -f "tcp port 5001" -w /tmp/tcp_session.pcap -a duration:10 -a filesize:30000 >/dev/null 2>&1 &
sleep 3
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -b 1M -t 2 2>&1 | tail -2
sleep 8
sudo pkill -x tshark 2>/dev/null
sudo cp /tmp/tcp_session.pcap /home/ubuntu/tcp_session.pcap 2>/dev/null
sudo chown ubuntu:ubuntu /home/ubuntu/tcp_session.pcap
echo "  кадрів: $(tshark -r /home/ubuntu/tcp_session.pcap 2>/dev/null | wc -l), файл: $(du -h /home/ubuntu/tcp_session.pcap 2>/dev/null | cut -f1)"
echo
echo "--- триходове рукостискання ---"
tshark -r /home/ubuntu/tcp_session.pcap 2>/dev/null | head -3
echo
echo "--- завершення з'єднання ---"
tshark -r /home/ubuntu/tcp_session.pcap -Y 'tcp.flags.fin==1 || tcp.flags.reset==1' 2>/dev/null | head -4
echo
echo "  максимальна довжина кадру: $(tshark -r /home/ubuntu/tcp_session.pcap -T fields -e frame.len 2>/dev/null | sort -n | tail -1) Б (MTU 1500 + 14 Ethernet)"
echo "  MSS у SYN                : $(tshark -r /home/ubuntu/tcp_session.pcap -Y 'tcp.flags.syn==1' -T fields -e tcp.options.mss_val 2>/dev/null | head -1) Б"
stop

line "КРОК 5. Чому в захопленні з offload кадри по 65 КБ"
for i in veth-a0 br0; do sudo ethtool -K $i tso on gso on gro on 2>/dev/null; done
sudo ip netns exec pc2 ethtool -K veth-a1 tso on gso on gro on 2>/dev/null
srv iperf -s
sudo nohup tshark -i br0 -f "tcp port 5001" -s 96 -w /tmp/off_on.pcap -a duration:8 >/dev/null 2>&1 &
sleep 2
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -b 100M -t 3 >/dev/null 2>&1
sleep 7
sudo chown ubuntu:ubuntu /tmp/off_on.pcap
echo "  offload УВІМКНЕНО, максимальний «кадр»: $(tshark -r /tmp/off_on.pcap -T fields -e frame.len 2>/dev/null | sort -n | tail -1) Б"
for i in veth-a0 br0; do sudo ethtool -K $i tso off gso off gro off 2>/dev/null; done
sudo ip netns exec pc2 ethtool -K veth-a1 tso off gso off gro off 2>/dev/null
sudo nohup tshark -i br0 -f "tcp port 5001" -s 96 -w /tmp/off_off.pcap -a duration:8 >/dev/null 2>&1 &
sleep 2
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -b 100M -t 3 >/dev/null 2>&1
sleep 7
sudo chown ubuntu:ubuntu /tmp/off_off.pcap
echo "  offload ВИМКНЕНО,  максимальний кадр      : $(tshark -r /tmp/off_off.pcap -T fields -e frame.len 2>/dev/null | sort -n | tail -1) Б"
stop
echo
echo "Точка захоплення бачить буфери до сегментації, тому з offload у файлі"
echo "з'являються псевдокадри, яких у сегменті не було. Висновки про розмір"
echo "сегмента з такого дампу робити не можна."

line "КРОК 6. iperf2 у режимі TCP не повідомляє про втрати"
srv iperf -s
sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -t 5 2>&1 | tail -3
echo
echo "  рядків зі словами lost/retr у виводі: $(sudo ip netns exec pc2 timeout 25 iperf -c 10.0.0.1 -t 3 2>&1 | grep -ciE 'lost|retr')"
echo "  Отже фраза «TCP показав 0% втрат» некоректна: інструмент такого"
echo "  поля взагалі не друкує. Ретрансмісії видно лише через iperf3 або nstat."
echo
echo "--- ретрансмісії за лічильниками ядра (iperf3) ---"
sudo systemctl stop s1 2>/dev/null; sleep 1
sudo systemd-run --unit=s1 --collect iperf3 -s >/dev/null 2>&1; sleep 2
sudo nstat -n >/dev/null 2>&1
sudo ip netns exec pc2 timeout 30 iperf3 -c 10.0.0.1 -t 5 -O 2 2>&1 | tail -4
sudo nstat 2>/dev/null | grep -E "TcpRetransSegs|TcpOutSegs" | head -2
stop
for i in veth-a0 br0; do sudo ethtool -K $i tso on gso on gro on 2>/dev/null; done
sudo ip netns exec pc2 ethtool -K veth-a1 tso on gso on gro on 2>/dev/null
gate
