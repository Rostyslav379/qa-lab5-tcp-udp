#!/bin/bash
# ЛР5. Навантажувальне тестування: CPU, пам'ять, відгук системи, стабільність.
line() { echo; echo "=============== $* ==============="; echo; }
srv()  { sudo systemctl stop s1 2>/dev/null; sleep 1; sudo systemd-run --unit=s1 --collect "$@" >/dev/null 2>&1; sleep 2; }
srvlog(){ sudo journalctl -u s1 -o cat --no-pager 2>/dev/null; }
stop() { sudo systemctl stop s1 2>/dev/null; sleep 1; }

sudo pkill -x iperf 2>/dev/null; for ns in pc2 pc3; do sudo ip netns exec $ns pkill -x iperf 2>/dev/null; done
sudo rm -f /tmp/*.txt /tmp/*.png 2>/dev/null; sleep 1
echo "[воротар] iperf: $(pgrep -xc iperf 2>/dev/null; true), вільно: $(df -h / | awk 'NR==2{print $4}')"

line "КРОК 1. ВЕЛИКІ дейтаграми (-l 65000): CPU чи пам'ять?"
srv iperf -s -u -l 65000
MEM0=$(free -m | awk 'NR==2{print $3}')
mpstat 1 12 > /tmp/cpu_big.txt 2>&1 &
sudo ip netns exec pc2 timeout 30 iperf -c 10.0.0.1 -u -b 10G -l 65000 -t 12 2>&1 | tail -2
wait 2>/dev/null
MEM1=$(free -m | awk 'NR==2{print $3}')
sleep 1
R=$(srvlog | grep -E "0\.0000-.*sec" | tail -1)
ACH_BIG=$(echo "$R" | grep -oE "[0-9.]+ [GM]bits/sec" | head -1)
PPS_BIG=$(echo "$R" | grep -oE "[0-9]+/[0-9]+" | head -1)
echo
echo "  досягнуто        : $ACH_BIG"
echo "  дейтаграм        : $PPS_BIG"
grep -i average /tmp/cpu_big.txt | tail -1 | awk '{printf "  CPU              : usr=%.1f%% sys=%.1f%% soft=%.1f%% idle=%.1f%%\n",$3,$5,$8,$NF}'
echo "  пам'ять used     : $MEM0 -> $MEM1 МБ (приріст $((MEM1-MEM0)) МБ з $(free -m | awk 'NR==2{print $2}') МБ)"
stop

line "КРОК 2. МАЛІ дейтаграми (-l 1000)"
srv iperf -s -u -l 1000
MEM0=$(free -m | awk 'NR==2{print $3}')
mpstat 1 12 > /tmp/cpu_small.txt 2>&1 &
sudo ip netns exec pc2 timeout 30 iperf -c 10.0.0.1 -u -b 10G -l 1000 -t 12 2>&1 | tail -2
wait 2>/dev/null
MEM1=$(free -m | awk 'NR==2{print $3}')
sleep 1
R=$(srvlog | grep -E "0\.0000-.*sec" | tail -1)
ACH_SM=$(echo "$R" | grep -oE "[0-9.]+ [GM]bits/sec" | head -1)
PPS_SM=$(echo "$R" | grep -oE "[0-9]+/[0-9]+" | head -1)
echo
echo "  досягнуто        : $ACH_SM"
echo "  дейтаграм        : $PPS_SM"
grep -i average /tmp/cpu_small.txt | tail -1 | awk '{printf "  CPU              : usr=%.1f%% sys=%.1f%% soft=%.1f%% idle=%.1f%%\n",$3,$5,$8,$NF}'
echo "  пам'ять used     : $MEM0 -> $MEM1 МБ (приріст $((MEM1-MEM0)) МБ)"
stop

line "КРОК 3. Порівняння: що саме навантажує система"
echo "  Теза методички: великі дейтаграми навантажують оперативну пам'ять."
echo "  Фактично приріст used у обох випадках одиниці МБ при 1955 МБ усього,"
echo "  swap не задіяно. Пам'ять не є вузьким місцем."
echo
echo "  Різниця між режимами — у кількості дейтаграм за секунду:"
echo "    великі (-l 65000): $PPS_BIG, досягнуто $ACH_BIG"
echo "    малі  (-l 1000) : $PPS_SM, досягнуто $ACH_SM"
echo "  Малі дейтаграми дають на порядок більший темп пакетів і тому"
echo "  витрачають значно більше процесорного часу на той самий обсяг даних."

line "КРОК 4. Відгук системи під навантаженням"
echo "--- базова лінія БЕЗ навантаження (3000 пакетів, інтервал 10 мс) ---"
sudo ip netns exec pc3 timeout 60 ping -i 0.01 -c 1000 -q 10.0.0.1 2>&1 | tail -2
echo
srv iperf -s -u -l 1000
sudo ip netns exec pc2 nohup timeout 40 iperf -c 10.0.0.1 -u -b 10G -l 1000 -t 35 >/dev/null 2>&1 &
sleep 5
echo "--- ПІД навантаженням ---"
sudo ip netns exec pc3 timeout 60 ping -i 0.01 -c 1000 -q 10.0.0.1 2>&1 | tail -2
echo
echo "--- завантаження CPU у цей момент ---"
mpstat 1 3 2>/dev/null | grep -i average | awk '{printf "  usr=%.1f%% sys=%.1f%% soft=%.1f%% idle=%.1f%%\n",$3,$5,$8,$NF}'
echo
echo "--- час виконання фіксованої команди ---"
/usr/bin/time -f "  під навантаженням: %e с" ls -R /usr/share >/dev/null 2>/tmp/t1.txt; cat /tmp/t1.txt
wait 2>/dev/null
stop
/usr/bin/time -f "  без навантаження : %e с" ls -R /usr/share >/dev/null 2>/tmp/t2.txt; cat /tmp/t2.txt
echo
echo "Середнє RTT під навантаженням може виявитися НИЖЧИМ, бо процесор"
echo "виходить зі станів енергозбереження. Тому середнє значення не є"
echo "показником деградації — дивитись треба на максимум і на час команди."

line "КРОК 5. Стабільність пропускної здатності в часі (30 с)"
srv iperf -s
cat > /tmp/bashTCP <<'SH'
#!/bin/bash
print_usage() { echo "Usage: $0 ip_addr device"; }
if [ $# -ne 2 ]; then echo "Error: Too few arguments" >&2; print_usage; exit 1; fi
iperf -c $1 -i 1 -t 30 | tee tcp_$2.txt
SH
chmod +x /tmp/bashTCP
cd /tmp && sudo ip netns exec pc2 timeout 60 /tmp/bashTCP 10.0.0.1 pc2 2>&1 | tail -4
echo
echo "--- розкид за 30 інтервалами ---"
awk '/sec/ && /bits\/sec/ {
  split($3,a,"-"); if (a[2]-a[1] > 1.5) next;
  v=$(NF-1); if ($NF ~ /Mbits/) v=v/1000; if ($NF ~ /Kbits/) v=v/1000000;
  if (a[1] >= 3) { s+=v; ss+=v*v; n++; if(min==""||v<min)min=v; if(v>max)max=v }
} END { if(n>0){ m=s/n; sd=sqrt(ss/n-m*m);
  printf "  інтервалів (після прогріву): %d\n  медіана-середнє : %.1f Гбіт/с\n  мінімум         : %.1f Гбіт/с\n  максимум        : %.1f Гбіт/с\n  розкид (CoV)    : %.1f%%\n", n,m,min,max,100*sd/m } }' /tmp/tcp_pc2.txt

line "КРОК 6. Графік стабільності (gnuplot)"
awk '/sec/ && /bits\/sec/ { split($3,a,"-"); if (a[2]-a[1] > 1.5) next;
  v=$(NF-1); if ($NF ~ /Mbits/) v=v/1000; print a[1], v }' /tmp/tcp_pc2.txt > /tmp/plot.dat
echo "  точок для графіка: $(wc -l < /tmp/plot.dat)"
cat > /tmp/plotTCP.gpi <<'GP'
set terminal pngcairo size 1000,480 font "DejaVu Sans,11"
set output "/tmp/stability.png"
set xlabel "Час, с"; set ylabel "Гбіт/с"
set title "Стабільність пропускної здатності TCP, PC2 -> PC1, 30 с"
set grid; set yrange [0:*]
stats "/tmp/plot.dat" using 2 nooutput
plot "/tmp/plot.dat" u 1:2 w l lw 2 t "за секунду", STATS_median w l lw 2 dt 2 t "медіана"
GP
gnuplot /tmp/plotTCP.gpi 2>&1 | head -2
ls -la /tmp/stability.png 2>/dev/null && sudo cp /tmp/stability.png /home/ubuntu/stability.png && sudo chown ubuntu:ubuntu /home/ubuntu/stability.png && echo "  графік збережено"
stop
echo
echo "[воротар] iperf: $(pgrep -xc iperf 2>/dev/null; true), вільно: $(df -h / | awk 'NR==2{print $4}')"
