# Консолідований тест-план: TCP/UDP та навантажувальне тестування (ЛР5)

**Об'єкт тестування:** стек TCP/IP ядра Linux 6.8.0-147 (aarch64) та тракти передачі стенда qa-lab.
**Інструменти:** iperf 2.1.9, iperf3 3.16, tshark, nstat/netstat, mpstat/sar, conntrack, tc/netem, gnuplot 6.0.
**Стенд:** multipass VM `qa-lab` (2 vCPU, 1955 MB RAM, swap=0): PC1 = root netns (enp0s1 192.168.252.8/24, br0 10.0.0.1/8, MASQUERADE для 10.0.0.0/8), PC2 = netns `pc2` (10.0.0.10), PC3 = netns `pc3` (10.0.0.11); зовнішня VM `qa-lab2` (192.168.252.9, 1 vCPU, 951 MB).

---

## 0. Терміни, домовленості та загальні правила вимірювання

Ці правила є обов'язковими для **всіх** тест-кейсів нижче; вони виправляють дефекти, виявлені під час рев'ю методики курсу.

| № | Правило | Обґрунтування (виміряно на стенді) |
|---|---|---|
| П1 | **UDP-клієнт запускається лише з явним `-b`.** Прогін без `-b` вважається недійсним. | iperf 2.1.9 і iperf3 мають дефолтний шейпер **1 Мбіт/с**: `iperf -c 10.0.0.1 -u -t 3` → `1.05 Mbits/sec, 0/271 (0%)`. «0% втрат» тут не є властивістю мережі. |
| П2 | **`-l` дублюється на сервері й на клієнті.** | Сервер iperf2 без `-l` читає дейтаграму в буфер 1470 Б і рахує лише прочитане: клієнт 1.07 Гбіт/с ↔ Server Report 23.9 Мбіт/с (заниження ×45). Контроль: 8351 × 1470 Б = 11.71 MiB = «11.7 MBytes» сервера побайтово. |
| П3 | **Шлях вимірювання — обов'язкова колонка в кожній таблиці результатів.** TCP і UDP порівнюються лише в межах одного шляху. | TCP: veth/br0 = 56–95 Гбіт/с, qa-lab→qa-lab2 = 2.6–4.5 Гбіт/с, через NAT = 4.19 Гбіт/с. Різниця ×21 — це властивість шляху, а не протоколу. |
| П4 | **Опорним (reference) трактом призначається PC1 ↔ qa-lab2.** Результати на veth маркуються «внутрішньоядерний тракт, не є вимірюванням мережі». | veth-пара не має серіалізації й носія; irtt 21–44 мкс проти 349–685 мкс на опорному. CoV опорного ≈ 11%, veth — розкид ×11 на незмінній конфігурації. |
| П5 | **≥5 повторів, перші 5 с кожного прогону відкидаються (warm-up).** Звітується медіана + p25/p75 (або min/max) + CoV. Одне число з хвоста виводу iperf результатом не є. | TCP slow start, прогрів кешів, розгін частоти; на veth один прогін дав 6.47, інший 72.1 Гбіт/с. |
| П6 | **Втрати UDP локалізуються лічильниками ядра**, а не приписуються «мережі». | `Lost` у Server Report = дельта `UdpRcvbufErrors` з точністю до пакета (131↔131, 925↔925) при `rx_dropped=0` на br0. `net.core.rmem_max = 212992` (208 КБ). |
| П7 | **Термін «MTBF» не вживається** для 30–300-секундних прогонів. Правильна назва — «тест стабільності пропускної здатності в часі». | MTBF = mean time between failures, потребує десятків годин і статистики відмов. |
| П8 | Перед кожним заліковим виміром: `pgrep -a iperf` порожній на **обох** VM. | Зафіксовано паразитний потік [2] (326 351 дейтаграм, 31% втрат), що підмішався в `[SUM]` сервера. |

**Шаблон запуску сервера (не гине разом із неінтерактивною сесією `multipass exec`):**

```bash
sudo pkill -x iperf; sleep 1
sudo systemd-run --unit=srv --collect iperf -s -u -l <same_as_client> -i 1
sudo journalctl -u srv -o cat --no-pager | tail -6   # читання звіту сервера
sudo systemctl stop srv
```

**Шаблон зняття дельт лічильників (кумулятивні значення `/proc/net/snmp` напряму не використовуються):**

```bash
# /usr/local/bin/snap.sh
nstat -n                                     # обнулити базу перед прогоном
# ... прогін ...
nstat | grep -E "IpReasmReqds|IpReasmOKs|IpReasmFails|UdpInDatagrams|UdpInErrors|UdpRcvbufErrors|TcpRetransSegs"
```

---

## 1. Рівні тестування

Курс вимагає явного зіставлення тест-кейсів із рівнями тестування (ISTQB Test Levels). Нижче — відображення, прийняте в цьому плані.

| Рівень | Що є об'єктом | Оракул (джерело очікуваного результату) | Тест-кейси |
|---|---|---|---|
| **Компонентний** (component / unit) | Окремий протокол L4 у відриві від застосунку: встановлення та розрив з'єднання, реакція на закритий порт, відсутність рукостискання в UDP, фрагментація на рівні IP | RFC 793 / RFC 768 / RFC 791, захоплення tshark | TC-02, TC-07 |
| **Інтеграційний** (integration) | Взаємодія двох вузлів через спільний Ethernet-сегмент br0 та через віртуальну мережу між VM; коректність самого інструмента вимірювання | Узгодженість звітів клієнта і сервера, лічильники ядра | TC-03, TC-04, TC-05, TC-06, TC-08, TC-09, TC-13, TC-14 |
| **Системний** (system) | Наскрізний шлях netns → veth → br0 → ip_forward → MASQUERADE → enp0s1 → qa-lab2, а також поведінка системи в цілому (CPU, пам'ять, відгук) під навантаженням | Лічильники ОС (mpstat, vmstat, conntrack), пороги з тест-плану | TC-04, TC-10, TC-11, TC-12 |
| **Інструментальний / воротар якості даних** | Цілісність самого прогону: чи відбувся вимір узагалі | Збіг фактичної тривалості з `-t`, наявність Server Report | TC-01 |
| **Приймальний** (acceptance) | **Не представлений.** У лабораторній роботі немає замовника й критеріїв приймання, тому рівень свідомо не використовується; замість нього введено внутрішній воротар якості даних (TC-01). | — | — |

**Типи тестування, застосовані в плані:** функціональне (протокольна коректність), негативне (помилкові конфігурації та пастки методики), продуктивність, навантажувальне, стрес, надійність/стабільність, діагностичне (локалізація причини).

---

## 2. Порядок виконання і контроль витоку стану

Кейси впорядковано так, щоб жоден не залишав після себе зміненої конфігурації для наступного:

1. **TC-01** іде першим — він є вхідним фільтром якості даних для всіх інших.
2. **TC-02** тимчасово вимикає TSO/GSO/GRO і **обов'язково вмикає їх назад** останнім кроком.
3. **TC-03 … TC-09** не змінюють налаштувань ядра, окрім TC-08, який піднімає `net.core.rmem_max` і **повертає 212992** у кроці teardown.
4. **TC-10 … TC-12** — навантажувальні й довгі; виконуються після функціональних, щоб теплові/кешові ефекти не зміщували базові лінії.
5. **TC-13, TC-14** — останні, бо вносять `tc netem` (штучні втрати й обмеження смуги). Кожен завершується `tc qdisc del`, після чого виконується контрольний прогін TC-03 для підтвердження повернення стенда у вихідний стан.

Між кейсами обов'язково: `sudo pkill -x iperf` на обох VM та `pgrep -a iperf` (має бути порожньо).

---

## 3. Тест-кейси

### TC-01. Цілісність прогону: фактична тривалість, наявність Server Report, відсутність сторонніх потоків

| | |
|---|---|
| **Рівень** | Інструментальний (воротар якості даних для TC-02…TC-14) |
| **Тип** | Негативний / контроль якості даних |
| **Пріоритет** | Критичний |

**Передумови й кроки:**

```bash
# A. Передумови стенда
multipass exec qa-lab -- df -h /                       # потрібно >= 2 GB вільно
multipass exec qa-lab -- pgrep -a iperf                # має бути порожньо
multipass exec qa-lab2 -- pgrep -a iperf               # має бути порожньо
multipass exec qa-lab -- sysctl net.core.rmem_max net.core.rmem_default \
    net.ipv4.tcp_congestion_control net.netfilter.nf_conntrack_max
multipass exec qa-lab -- cat /sys/class/net/br0/mtu
multipass exec qa-lab -- nproc; multipass exec qa-lab -- free -m | sed -n 2p

# B. Контрольний прогін і перевірка його цілісності
multipass exec qa-lab -- sudo systemd-run --unit=t3 --collect iperf -s
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -i 1 -t 30 | tee ~/tcp_run1.txt

awk '/sec/ {split($3,a,"-"); last=a[2]} END {printf "факт=%s, задано=30\n", last}' ~/tcp_run1.txt
grep -c "sec" ~/tcp_run1.txt                            # очікується 31 (30 інтервалів + підсумок)
grep -E "shutdown failed|read failed|connect failed|Connection refused|WARNING" ~/tcp_run1.txt
grep -E "^\[" ~/tcp_run1.txt | grep -vc "0.0000-"       # кількість точок для графіка = 30

multipass exec qa-lab -- sudo systemctl stop t3
```

**Метрика:** фактична тривалість підсумкового інтервалу vs `-t`; кількість інтервальних рядків; наявність рядків про помилки з'єднання; для UDP — наявність рівно одного блоку `Server Report`.

**Критерій проходження (PASS):** підсумковий інтервал дорівнює `-t` з похибкою < 2%; кількість інтервальних рядків = `-t`; жодного рядка `shutdown failed` / `read failed` / `connect failed` / `did not receive ack`; `pgrep -a iperf` до прогону порожній; вільного місця на `/` ≥ 2 GB.
**FAIL:** будь-яка з умов порушена → прогін **не вноситься в таблицю результатів і не подається на графік**, а розслідується як інцидент.

**Доказ (виміряно):** відтворено три різні обриви, і в усіх трьох iperf повернув код 0 та надрукував правдоподібну цифру смуги: (1) `-t 10` завершився на `0.0000-1.8969 sec 12.4 GBytes 56.0 Gbits/sec` з `shutdown failed: Transport endpoint is not connected`; (2) `-t 10` на опорному тракті завершився на `0.0000-7.0770 sec`; (3) UDP `-t 8 -b 70G -l 65000` завершився на `0.0000-0.3006 sec`. Окремо: при 100% заповненому `/` прогін `iperf -t 10 | tee` обірвався на 7.38 с через SIGPIPE від `tee`, тоді як той самий прогін без конвеєра відпрацював повністю.

---

### TC-02. TCP: рукостискання, розрив, негативний сценарій «порт закрито» — із вимкненими офлоадами

| | |
|---|---|
| **Рівень** | Компонентний (протокол L4) |
| **Тип** | Функціональний (позитивний + негативний) |
| **Пріоритет** | Високий |

**Кроки:**

```bash
# 1. ПЕРЕДУМОВА: вимкнути офлоади з ОБОХ боків, інакше в дамп потраплять GSO-суперкадри
multipass exec qa-lab -- sudo ethtool -K veth-a0 tso off gso off gro off
multipass exec qa-lab -- sudo ip netns exec pc2 ethtool -K veth-a1 tso off gso off gro off
multipass exec qa-lab -- sudo ethtool -K br0 tso off gso off gro off
multipass exec qa-lab -- ethtool -k veth-a0 | grep -E "segmentation-offload|receive-offload"

# 2. Позитивний сценарій
multipass exec qa-lab -- sudo systemd-run --unit=t1 --collect iperf -s
multipass exec qa-lab -- sudo timeout 15 tshark -i br0 -f "tcp port 5001" \
    -a filesize:51200 -w /tmp/tc02_ok.pcap &
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -t 2; echo rc=$?

multipass exec qa-lab -- sudo tshark -r /tmp/tc02_ok.pcap \
    -Y "tcp.flags.syn==1 or tcp.flags.fin==1 or tcp.flags.reset==1" \
    -T fields -e frame.number -e ip.src -e ip.dst -e tcp.flags.str -e tcp.analysis.initial_rtt
multipass exec qa-lab -- sudo tshark -r /tmp/tc02_ok.pcap -T fields -e frame.len | sort -n | uniq -c | tail -3
multipass exec qa-lab -- sudo tshark -r /tmp/tc02_ok.pcap -Y "tcp.analysis.retransmission" | wc -l

# 3. Негативний сценарій: порт закрито
multipass exec qa-lab -- sudo systemctl stop t1
multipass exec qa-lab -- ss -ltn | grep ':5001'          # очікується порожньо
multipass exec qa-lab -- sudo timeout 10 tshark -i br0 -f "tcp port 5001" -w /tmp/tc02_refused.pcap &
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -t 2; echo rc=$?
multipass exec qa-lab -- sudo tshark -r /tmp/tc02_refused.pcap -T fields -e ip.src -e ip.dst -e tcp.flags.str

# 4. TEARDOWN: повернути офлоади
multipass exec qa-lab -- sudo ethtool -K veth-a0 tso on gso on gro on
multipass exec qa-lab -- sudo ip netns exec pc2 ethtool -K veth-a1 tso on gso on gro on
multipass exec qa-lab -- sudo ethtool -K br0 tso on gso on gro on
```

**Метрика:** послідовність прапорців TCP; `tcp.analysis.initial_rtt`; розподіл `frame.len`; кількість ретрансмісій; код повернення клієнта.

**Критерій проходження:**
*Позитивний:* рівно один SYN (10.0.0.10 → 10.0.0.1), один SYN,ACK, далі ACK; розрив — дві пари FIN,ACK; жодного RST до завершення передачі; `initial_rtt ≤ 5 мс`; ретрансмісій 0; `rc=0`. **Окремо: у дампі відсутні кадри довжиною > 1514 Б** — це доказ, що офлоади дійсно вимкнено і вимір сегментації дійсний.
*Негативний:* `tcp connect failed: Connection refused`, `rc ≠ 0`, у дампі SYN → RST,ACK протягом ≤ 10 мс, повторних SYN не більше 3.
**FAIL:** з'єднання встановлюється на закритому порту; у дампі є кадри 65226 Б (офлоади не вимкнено) → усі висновки про сегментацію недійсні.

**Доказ (виміряно):** позитивне захоплення дало `S / A··S` і дві пари `A···F`, `tcp.analysis.initial_rtt = 0.000034167 с`, ретрансмісій 0; негативний сценарій відтворено (`S → A·R`). **Дефект, який цей кейс виправляє:** у попередньому дампі `transcript_01_tcp.log` розподіл довжин був `35057 кадрів × 65226 Б` і лише `2547 × 1514 Б` — тобто спостерігалися GSO-суперкадри, яких на дроті не існує, при оголошеному в SYN `MSS=1460`. Без кроку 1 кейс дає завідомо неправильну картину. Параметри сесії: `icwnd/mss/irtt = 14/1448/42`.

---

### TC-03. Базова лінія TCP на опорному тракті: медіана, IQR, CoV, ретрансмісії

| | |
|---|---|
| **Рівень** | Інтеграційний |
| **Тип** | Продуктивність / статистична валідність |
| **Пріоритет** | Критичний |

**Кроки:**

```bash
multipass exec qa-lab2 -- sudo systemd-run --unit=t2 --collect iperf -s

# 10 прогонів по 35 с з паузою 5 с
multipass exec qa-lab -- bash -c \
 'for i in $(seq 1 10); do iperf -c 192.168.252.9 -t 35 -i 1 -y C > /tmp/run$i.csv; sleep 5; done'

# Вибірка per-second: відкинути перші 5 с (warm-up) і підсумковий рядок
multipass exec qa-lab -- bash -c \
 "cat /tmp/run*.csv | awk -F, '{split(\$7,t,\"-\"); if (t[1]+0>=5 && t[2]-t[1]<=1.5) print \$9/1e9}' \
  | sort -n > /tmp/samples.txt; wc -l /tmp/samples.txt"

multipass exec qa-lab -- bash -c \
 "awk '{v[NR]=\$1} END{printf \"n=%d median=%.2f p25=%.2f p75=%.2f min=%.2f max=%.2f\n\", \
  NR, v[int(NR*0.5)], v[int(NR*0.25)], v[int(NR*0.75)], v[1], v[NR]}' /tmp/samples.txt"
multipass exec qa-lab -- bash -c \
 "awk '{s+=\$1; ss+=\$1*\$1; n++} END{m=s/n; printf \"mean=%.2f CoV=%.1f%%\n\", m, 100*sqrt(ss/n-m*m)/m}' /tmp/samples.txt"

# Ретрансмісії, яких iperf2 не показує
multipass exec qa-lab -- iperf3 -c 192.168.252.9 -t 35 -O 5
multipass exec qa-lab2 -- sudo systemctl stop t2
```

**Метрика:** медіана, p25/p75, min/max, CoV per-second вибірки (Гбіт/с); `Retr` (iperf3); `n` — кількість валідних прогонів за TC-01.

**Критерій проходження:** усі 10 прогонів пройшли TC-01; `n ≥ 280` відліків; **CoV ≤ 15%** → медіана публікується як базова лінія; `Retr ≤ 5%` від переданих сегментів. Якщо CoV > 15% — вимірювання позначається невалідним, `n` збільшується, розкид явно зазначається у звіті.
**FAIL:** у звіті фігурує одне число без `n`, медіани й розкиду.

**Доказ (виміряно):** опорний тракт PC1 → qa-lab2: 3.21 / 3.26 / 3.45 / 3.81 / 4.18 / 4.48 Гбіт/с, CoV ≈ 11%, irtt 349–685 мкс; iperf3: 3.45 Гбіт/с sender, 3.44 receiver, `Retr=1238`. Для контрасту veth у межах однієї сесії без зміни конфігурації: 6.47 / 9.42 / 14.5 / 48.9 / 56.0 / 72.1 / 95.1 Гбіт/с — розкид ×15, тобто один прогін результатом не є. Формат `-y C` перевірено: поле 7 = інтервал, поле 8 = байти, поле 9 = біт/с.

---

### TC-04. Валідність тракту: veth/bridge — це memcpy у ядрі, а не канал зв'язку; перевірка NAT

| | |
|---|---|
| **Рівень** | Інтеграційний + системний (топологія стенда) |
| **Тип** | Архітектурний / валідація методики |
| **Пріоритет** | Високий |

**Кроки:**

```bash
# Шлях A: veth + bridge (всередині одного ядра)
multipass exec qa-lab -- sudo systemd-run --unit=t1 --collect iperf -s
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -t 30 -i 5
multipass exec qa-lab -- ethtool veth-a0 | grep -E "Speed|Duplex"
multipass exec qa-lab -- ethtool enp0s1 | grep -E "Speed|Duplex|Port"
multipass exec qa-lab -- sudo systemctl stop t1

# Шлях B: реальна віртуальна мережа між VM
multipass exec qa-lab2 -- sudo systemd-run --unit=t2 --collect iperf -s
multipass exec qa-lab -- iperf -c 192.168.252.9 -t 30 -i 5

# Шлях C: те саме, але через MASQUERADE
multipass exec qa-lab -- sudo conntrack -F
multipass exec qa-lab -- sudo iptables -t nat -L POSTROUTING -n -v   # лічильники ДО
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 192.168.252.9 -t 30 -i 5
multipass exec qa-lab -- sudo conntrack -L -p tcp -s 10.0.0.10 -d 192.168.252.9
multipass exec qa-lab -- sudo conntrack -S | head -3
multipass exec qa-lab -- sudo iptables -t nat -L POSTROUTING -n -v   # лічильники ПІСЛЯ
multipass exec qa-lab2 -- sudo systemctl stop t2
```

**Метрика:** TCP goodput на трьох шляхах і відношення між ними; `Speed/Duplex` інтерфейсів; наявність і зміст запису трансляції в conntrack; `conntrack -S` (insert_failed, drop).

**Критерій проходження:** три шляхи дають принципово різні числа, і ця різниця задокументована як властивість шляху; у conntrack присутній запис `src=10.0.0.10 dst=192.168.252.9 sport=X dport=5001` зі зворотним напрямком `src=192.168.252.9 dst=192.168.252.8` (доказ SNAT); `insert_failed=0`, `drop=0`; деградація шляху C відносно B ≤ 20%.
**Окремий критерій документації:** у звіті **відсутнє** речення виду «пропускна здатність мережі склала N Гбіт/с», підкріплене вимірюванням на шляху A.
**FAIL:** запис у conntrack відсутній або зворотна адреса не 192.168.252.8; числа різних шляхів зведено в одну таблицю без колонки «шлях».

**Доказ (виміряно):** шлях A = 56.0–95.1 Гбіт/с; шлях B = 2.62–4.48 Гбіт/с; шлях C = 4.19 Гбіт/с (TCP) і 839 Мбіт/с sender / 834 receiver при `-b 800M -l 1000`, втрати 0.6%. `ethtool veth-a0` декларує штучні `Speed: 10000Mb/s` при `tcp-segmentation-offload: on`; `ethtool enp0s1` → `Speed: Unknown!`, `Duplex: Unknown! (255)`, драйвер virtio_net. У conntrack зафіксовано `udp src=10.0.0.10 dst=192.168.252.9 sport=57311 dport=5001 → src=192.168.252.9 dst=192.168.252.8`.
**Окреме застереження для звіту:** лічильник правила MASQUERADE після прогону на 1.76 GBytes показав лише **2 пакети / 144 байти** — це нормально (у таблицю `nat` потрапляє тільки перший пакет потоку, далі працює conntrack fast-path). Критерій «лічильник правила має дорівнювати обсягу трафіку» був би хибним.

---

### TC-05. Пастка дефолтної смуги UDP: «1.05 Мбіт/с, 0% втрат» не є вимірюванням

| | |
|---|---|
| **Рівень** | Інтеграційний |
| **Тип** | Негативний / валідація методики |
| **Пріоритет** | Критичний |

**Кроки:**

```bash
multipass exec qa-lab -- sudo systemd-run --unit=u1 --collect iperf -s -u -i 1
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 5          # БЕЗ -b, як у методичці
multipass exec qa-lab -- sudo journalctl -u u1 -o cat --no-pager | tail -4
multipass exec qa-lab -- sudo ip netns exec pc2 iperf3 -c 10.0.0.1 -u -t 5         # той самий дефолт
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 5 -b 1G -l 1470  # контроль
multipass exec qa-lab -- sudo systemctl stop u1
```

**Метрика:** Bandwidth клієнта і сервера (Мбіт/с); Lost/Total; наявність `-b` у командному рядку; рядок `IPG target`.

**Критерій проходження:** продемонстровано, що без `-b` обидва інструменти віддають рівно ≈1.05 Мбіт/с і 0% втрат незалежно від тракту, а той самий тракт із `-b 1G` дає на три порядки більше. Тест вважається **проваленим як вимірювання**, якщо у звіті з'являється фраза «пропускна здатність UDP = 1.05 Мбіт/с» або «втрат у UDP немає».
**FAIL:** будь-який UDP-результат у підсумковій таблиці, отриманий без явного `-b`.

**Доказ (виміряно):** `iperf -c 10.0.0.1 -u -t 3` → клієнт 1.05 Mbits/sec, Server Report 1.05 Mbits/sec, `0/271 (0%)`, `Sending 1470 byte datagrams, IPG target: 11215.21 us`. `iperf3 -c 10.0.0.1 -u -t 3` → 1.05 Mbits/sec, `0/272 (0%)`. Той самий шлях із `-b 1G -l 1000` → 3.10 Gbits/sec (×3000). Для порівняння TCP по тому ж шляху — 95.1 Гбіт/с: без цього виправлення порівняння TCP vs UDP дало б хибний висновок «TCP у ~90 000 разів швидший».

---

### TC-06. Дефект методички: неузгоджений `-l` між клієнтом і сервером занижує результат у 45 разів

| | |
|---|---|
| **Рівень** | Інтеграційний (коректність інструмента вимірювання) |
| **Тип** | Негативний / конфігураційний |
| **Пріоритет** | Критичний |

**Кроки:**

```bash
# Прогін 1: сервер БЕЗ -l, як дослівно написано в методичці
multipass exec qa-lab -- sudo systemd-run --unit=u2a --collect iperf -s -u -i 1
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 5 -b 1G -l 65000
multipass exec qa-lab -- sudo journalctl -u u2a -o cat --no-pager | tail -4
multipass exec qa-lab -- sudo systemctl stop u2a

# Прогін 2: сервер з УЗГОДЖЕНИМ -l
multipass exec qa-lab -- sudo systemd-run --unit=u2b --collect iperf -s -u -i 1 -l 65000
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 5 -b 1G -l 65000
multipass exec qa-lab -- sudo journalctl -u u2b -o cat --no-pager | tail -4
multipass exec qa-lab -- sudo systemctl stop u2b

# Перевірка гіпотези «сервер рахував лише перші 1470 байт»
python3 -c "print(8351*1470/1024/1024, 'MiB')"
```

**Метрика:** відношення Bandwidth клієнта до Bandwidth у Server Report; `Transfer` сервера проти (прийняті дейтаграми × 1470 Б).

**Критерій проходження:** прогін 1 — розбіжність клієнт/сервер ≈ ×45; прогін 2 — розбіжність < 5%; контрольний розрахунок збігається з `Transfer` сервера з прогону 1 із точністю краще 1%, що **доводить** механізм обрізання до розміру дефолтного буфера. У тест-план вноситься обов'язкова вимога записувати `-l` обох сторін; усі UDP-вимірювання за оригінальним формулюванням методички визнаються недійсними й перезнімаються.
**FAIL:** у звіті наведено UDP-результат, де `-l` сервера й клієнта не збігаються.

**Доказ (виміряно, два незалежні прогони):**
- сервер без `-l`: клієнт `1.07 Gbits/sec`, Server Report `11.7 MBytes / 23.9 Mbits/sec, 131/8482 (1.5%)`. Прийнято 8482−131 = 8351 дейтаграм; 8351 × 1470 Б = **11.71 MiB** — збігається з «11.7 MBytes» побайтово;
- сервер із `-l 65000`: `623 MBytes / 1.05 Gbits/sec, 268/10325 (2.6%)`;
- інший прогін (`-t 4`): без `-l` → `24.3 Mbits/sec, 8/8263`; з `-l` → `1.07 Gbits/sec, 4/8263`. Клієнт в обох випадках надіслав 512 МБ.

Зверніть увагу: занижений результат виглядає благополучно за відсотком втрат — саме тому пастка небезпечна.

---

### TC-07. `-l 65000` при MTU 1500: вимірюється підсистема IP-фрагментації, а не UDP

| | |
|---|---|
| **Рівень** | Компонентний (мережевий рівень) + інтеграційний |
| **Тип** | Граничний / діагностичний |
| **Пріоритет** | Високий |

**Кроки:**

```bash
multipass exec qa-lab -- ip link show br0 | head -2
multipass exec qa-lab -- sudo ip netns exec pc2 ip link show veth-a1 | head -2

# Межа фрагментації з точністю до байта
multipass exec qa-lab -- sudo ip netns exec pc2 ping -M do -s 1472 -c 2 10.0.0.1   # проходить
multipass exec qa-lab -- sudo ip netns exec pc2 ping -M do -s 1473 -c 2 10.0.0.1   # Frag needed

multipass exec qa-lab -- sudo systemd-run --unit=u3 --collect iperf -s -u -i 1 -l 65000
multipass exec qa-lab -- sudo nstat -n
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 10 -b 1G -l 65000 -i 1
multipass exec qa-lab -- sudo nstat | grep -E "IpReasmReqds|IpReasmOKs|IpReasmFails"

# ПРАВИЛЬНИЙ фільтр захоплення: 'udp port 5001' ловить лише ПЕРШИЙ фрагмент кожної дейтаграми
multipass exec qa-lab -- sudo timeout 5 tshark -i br0 -f "ip proto 17 and host 10.0.0.10" -c 100 \
    -T fields -e ip.id -e ip.flags.mf -e ip.frag_offset -e frame.len 2>/dev/null | head -50
# Контраст: кількість кадрів під «наївним» фільтром
multipass exec qa-lab -- sudo timeout 5 tshark -i br0 -f "udp port 5001" -c 100 2>/dev/null | wc -l

# Контроль без фрагментації
multipass exec qa-lab -- sudo systemctl stop u3
multipass exec qa-lab -- sudo systemd-run --unit=u3b --collect iperf -s -u -i 1 -l 1472
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -t 10 -b 1G -l 1472
multipass exec qa-lab -- sudo systemctl stop u3b
```

**Метрика:** `IpReasmReqds / IpReasmOKs / IpReasmFails`; кількість фрагментів на дейтаграму; MTU шляху; кількість кадрів у дампі під двома різними BPF-фільтрами.

**Критерій проходження:** `IpReasmReqds / IpReasmOKs = 44 ± 1` (65000 Б → 44×1480 + хвіст); у дампі видно серії пакетів з однаковим `ip.id`, `MF=1` і зростаючим `frag_offset`; `ping -s 1472` проходить, `-s 1473` повертає `Frag needed and DF set`; фільтр `udp port 5001` дає приблизно в 44 рази менше кадрів, ніж `ip proto 17 and host 10.0.0.10`.
**Обов'язковий висновок для звіту:** при `-l 65000` втрата **одного** фрагмента знищує всю 65000-байтну дейтаграму, тому відсоток втрат дейтаграм завищений приблизно в 44 рази відносно фізичного відсотка втрат кадрів — **порівнювати цей відсоток із результатом прогону `-l 1000` некоректно, це різні величини** (амплификація втрат при фрагментації).
**FAIL:** у звіті відсотки втрат для `-l 65000` і `-l 1000` зведено в одну колонку й порівняно напряму; захоплення зроблено фільтром `udp port 5001` і за ним пораховано кадри.

**Доказ (виміряно):** `IpReasmReqds=454300` при `IpReasmOKs=10325` → рівно **44.0** фрагмента на дейтаграму; незалежний прогін: `373252 / 8483` → теж 44.0; третій: `908688 / 20652` → 44.0. MTU br0 = 1500, MSS у TCP-сесії = 1448. Захоплення фільтром `udp port 5001` за прогін `-l 65000 -b 1G -t 4` дало **8264 кадри** (8263 довжиною 1514 Б, усі з `ip.flags.mf==1`) замість очікуваних ~372 000 — тобто у дамп потрапив лише перший фрагмент кожної дейтаграми.

---

### TC-08. Rate sweep замість `-b 70G`; локалізація місця втрат (сокет-буфер приймача, а не мережа)

| | |
|---|---|
| **Рівень** | Інтеграційний + системний (хост приймача) |
| **Тип** | Навантажувальний / діагностичний |
| **Пріоритет** | Критичний |

**Кроки:**

```bash
multipass exec qa-lab -- sysctl net.core.rmem_max net.core.rmem_default
multipass exec qa-lab -- sudo systemd-run --unit=u4 --collect iperf -s -u -i 1 -l 65000

# A. Rate sweep: знайти точку насичення (замість одного -b 70G)
for b in 0.5G 1G 2G 4G 8G; do
  multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -b $b -l 65000 -t 20 -i 5
  multipass exec qa-lab -- sudo journalctl -u u4 -o cat --no-pager | tail -2
  sleep 5
done

# B. Локалізація втрат для точки насичення
multipass exec qa-lab -- sudo nstat -n
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -b 2G -l 65000 -t 20
multipass exec qa-lab -- sudo nstat | grep -E "UdpInErrors|UdpRcvbufErrors|IpReasmFails"
multipass exec qa-lab -- ip -s link show br0 | grep -A1 RX
multipass exec qa-lab -- awk '{s+=strtonum("0x" $2)} END {print "softnet_dropped=" s}' /proc/net/softnet_stat
multipass exec qa-lab -- sudo ip netns exec pc2 tc -s qdisc show dev veth-a1 | grep dropped
multipass exec qa-lab -- ss -u -a -m | grep -A1 5001

# C. Контроль: збільшити приймальний буфер — «мережа» не змінилась, а втрати мають впасти
multipass exec qa-lab -- sudo systemctl stop u4
multipass exec qa-lab -- sudo sysctl -w net.core.rmem_max=16777216
multipass exec qa-lab -- sudo systemd-run --unit=u4b --collect iperf -s -u -i 1 -l 65000 -w 8M
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -b 2G -l 65000 -t 20
multipass exec qa-lab -- sudo systemctl stop u4b

# TEARDOWN: повернути вихідне значення
multipass exec qa-lab -- sudo sysctl -w net.core.rmem_max=212992
```

**Метрика:** залежність goodput і % втрат від заданої `-b`; точка насичення; дельти `UdpInErrors`, `UdpRcvbufErrors`, `IpReasmFails`, `rx_dropped`, `softnet_dropped`, `tc dropped`.

**Таблиця локалізації втрат (обов'язкова для кожного UDP-кейсу):**

| Де загубилось | Як побачити |
|---|---|
| Передавач не встиг | `Sent datagrams` клієнта vs `UdpOutDatagrams`; `tc -s qdisc` → `dropped`; `SndbufErrors` |
| Черга приймача / драйвер | `ip -s link show br0` → RX `dropped`; `softnet_stat` кол. 2 |
| **Socket-буфер приймача** (найчастіше тут) | `UdpInErrors` == `UdpRcvbufErrors`; `ss -u -a -m` → `d` і `rb` |
| Збій реасемблінгу | `IpReasmReqds / IpReasmOKs / IpReasmFails / ReasmTimeout` |
| Справжня втрата на шляху | різниця tshark на передавачі й на приймачі (на цьому стенді має бути 0) |

**Критерій проходження:** побудовано криву «offered rate → goodput / % втрат» мінімум з 5 точок і явно названо точку насичення; **дельта `UdpRcvbufErrors` дорівнює `Lost` зі Server Report** (±1%) при `rx_dropped = 0` і `IpReasmFails = 0`; після підняття `rmem_max` і `-w 8M` відсоток втрат падає при незмінній «мережі». Формулювання «мережа втрачає X% пакетів» без цієї перевірки вважається недоведеним.
**FAIL:** у звіті втрати приписано мережі; замість свіпу подано єдину точку `-b 70G`.

**Доказ (виміряно, три незалежні збіги):** Server Report `131/8482` ↔ `UdpInErrors=131, UdpRcvbufErrors=131`; Server Report `925/161892 (0.57%)` ↔ приріст `RcvbufErrors` рівно **925**; `836/20652` ↔ `UdpRcvbufErrors=836`. При цьому `ip -s link show br0`: RX dropped 0, errors 0; TX dropped 0. `net.core.rmem_max = 212992` (208 КБ — менше за **чотири** дейтаграми по 65000 Б), iperf друкує `UDP buffer size: 208 KByte (default)`.
**Чому `-b 70G` виключено:** `-b 70G` недосяжне на будь-якому тракті стенда й працює просто як «без обмеження». Прогін `-t 8 -b 70G -l 65000` надрукував `16.0 GBytes / 17.2 Gbits/sec, Sent 264097 datagrams`, після чого — `read failed: Connection refused` ×3 і `WARNING: did not receive ack of last datagram after 10 tries`, **Server Report відсутній повністю**, код виходу 0. Тобто єдина надрукована цифра — швидкість `sendto()` проти мертвого сервера, завищена ≈×16 відносно реальної приймальної здатності 1.05 Гбіт/с.

---

### TC-09. Чесне порівняння TCP vs UDP: один шлях, однаковий offered rate

| | |
|---|---|
| **Рівень** | Інтеграційний |
| **Тип** | Продуктивність / порівняльний |
| **Пріоритет** | Високий |

**Кроки:**

```bash
# 1. Виміряти TCP на опорному тракті (беремо медіану з TC-03)
multipass exec qa-lab2 -- sudo systemd-run --unit=t2 --collect iperf -s
multipass exec qa-lab -- bash -c 'for i in 1 2 3 4 5; do iperf -c 192.168.252.9 -t 35 -i 1 -y C > /tmp/tcp$i.csv; sleep 5; done'
multipass exec qa-lab2 -- sudo systemctl stop t2

# 2. UDP на ТОМУ САМОМУ шляху, з -b, рівним медіані TCP (припустимо 3.4G), і з -l 1472
multipass exec qa-lab2 -- sudo systemd-run --unit=u9 --collect iperf -s -u -i 1 -l 1472
multipass exec qa-lab -- bash -c 'for i in 1 2 3 4 5; do iperf -c 192.168.252.9 -u -b 3.4G -l 1472 -t 35 -i 1; sleep 5; done'
multipass exec qa-lab2 -- sudo journalctl -u u9 -o cat --no-pager | tail -20

# 3. Другий режим: свіп -b від 1G до точки насичення (див. TC-08)
multipass exec qa-lab -- bash -c 'for b in 1G 2G 3G 4G 6G; do iperf -c 192.168.252.9 -u -b $b -l 1472 -t 20; sleep 5; done'
multipass exec qa-lab2 -- sudo systemctl stop u9
```

**Метрика:** медіана goodput TCP (Гбіт/с) проти прийнятого goodput UDP при тому самому offered rate; % втрат UDP; `Retr` TCP; джитер.

**Критерій проходження:** TCP і UDP виміряно на **одному** шляху, з однаковим `-l`-класом і з явно заданим `-b`; у висновку сформульовано **різні критерії для двох протоколів**: для TCP — goodput + `Retr` + стабільність по інтервалах (втрат як метрики не існує, їх приховує ретрансмісія); для UDP — втрати + джитер (немає flow control, тому зростання втрат вище точки насичення є **очікуваною**, а не дефектною поведінкою).
**FAIL:** порівняння чисел, отриманих на різних шляхах або при різних offered rate; формулювання «TCP у N разів швидший за UDP» на основі прогону без `-b`.

**Доказ (виміряно):** приклад хибного порівняння, якого цей кейс уникає: TCP по veth 95.1 Гбіт/с проти UDP без `-b` 1.05 Мбіт/с → «TCP у 90 000 разів швидший». Коректні пари на одному шляху: veth TCP 56.0 Гбіт/с vs veth UDP `-b 3G -l 1000` 3.10 Гбіт/с (упирається в CPU, див. TC-10); NAT-шлях TCP 4.19 Гбіт/с vs UDP `-b 800M -l 1000` 834 Мбіт/с при 0.6% втрат.

---

### TC-10. Вартість пакета проти вартості байта: CPU при великих і малих дейтаграмах, нормовані метрики

| | |
|---|---|
| **Рівень** | Системний (ресурси хоста) |
| **Тип** | Стрес / навантажувальний |
| **Пріоритет** | Критичний |

**Кроки:**

```bash
multipass exec qa-lab -- nproc; multipass exec qa-lab -- free -m | sed -n 2p   # базова лінія RAM

# A. Великі дейтаграми
multipass exec qa-lab -- sudo systemd-run --unit=u5 --collect iperf -s -u -i 5 -l 65000
multipass exec qa-lab -- bash -c 'mpstat -P ALL 1 40 > /tmp/cpu_big.txt 2>&1 &'
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -b 8G -l 65000 -t 30 -i 5
multipass exec qa-lab -- free -m | sed -n 2p
multipass exec qa-lab -- grep Average /tmp/cpu_big.txt
multipass exec qa-lab -- sudo systemctl stop u5

# B. Малі дейтаграми (-b ВИЩЕ стелі, інакше тест не насичує систему)
multipass exec qa-lab -- sudo systemd-run --unit=u6 --collect iperf -s -u -i 5 -l 1000
multipass exec qa-lab -- bash -c 'mpstat -P ALL 1 40 > /tmp/cpu_small.txt 2>&1 &'
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -u -b 10G -l 1000 -t 30 -i 5
multipass exec qa-lab -- grep Average /tmp/cpu_small.txt
multipass exec qa-lab -- pidstat -u -p ALL 2 3 | grep -E "iperf|ksoftirqd"

# C. Контроль ізоляції: прибити сервер і клієнта до різних ядер
multipass exec qa-lab -- sudo systemctl stop u6
multipass exec qa-lab -- sudo systemd-run --unit=u6b --collect taskset -c 1 iperf -s -u -i 5 -l 1000
multipass exec qa-lab -- sudo ip netns exec pc2 taskset -c 0 iperf -c 10.0.0.1 -u -b 10G -l 1000 -t 30
multipass exec qa-lab -- sudo systemctl stop u6b
```

**Метрика:** `%usr / %sys / %soft / %idle / %steal` **по кожному ядру** (`mpstat -P ALL`, не `all`); pps; **нормовані метрики: `%CPU на Гбіт/с` і `cycles per packet`**; дельта `used` RAM.

**Критерій проходження:**
1. `%idle ≈ 0` під час обох прогонів (інакше навантаження не створено і тест недійсний);
2. різниця між A і B видна **саме в нормованій метриці**, а не в «обидва завантажили CPU»;
3. досягнута смуга менша за задану `-b` → результат кваліфікується як **вимір стелі генератора**, і в звіті подається у формі «X Гбіт/с при 2 vCPU завантажених на 99.5%, %idle = Y», без висновку «мережа тримає X Гбіт/с»;
4. `%steal = 0` (інакше вимір зіпсовано гіпервізором і перезнімається);
5. **явно спростовується теза методички «великі дейтаграми навантажують RAM»** числом приросту `used`.

**FAIL:** у звіті наведено лише `mpstat all` без розбивки `sys/soft` по ядрах; `-b` обрано нижче стелі, і тест фактично лише дотримується ліміту.

**Доказ (виміряно):**

| Прогін | Замовлено `-b` | Фактично | pps | CPU | Нормовано |
|---|---|---|---|---|---|
| `-l 65000 -b 70G` | 70 Гбіт/с | **17.4 Гбіт/с** | 33 513 | sys 33.0% / soft 20.1% (≈53%) | **3.05 %CPU/Гбіт** |
| `-l 1000 -b 3G` | 3 Гбіт/с | **3.20 Гбіт/с** | 402 680 | sys 25.4% / soft 21.5% (≈47%) | **14.7 %CPU/Гбіт** |
| `-l 1000 -b 70G` | 70 Гбіт/с | **3.56 Гбіт/с** | 464 905 | — | справжня стеля по pps |

Повне насичення: `-u -t 10 -b 3G -l 1000` → `mpstat` Average all `%usr=1.59, %sys=71.26, %soft=26.65, %idle=0.50`; CPU0 `%idle=1.01`, CPU1 `%idle=0.00`; `%steal=0.00`; втрати `150098/4026526 (3.7%)`.
**Спростована гіпотеза:** `used` RAM за 8 с на 17 Гбіт/с із `-l 65000`: **328 MB → 331 MB (+3 MB)** при total 1955 MB і swap=0; `%iowait=0`. Отже `-l 65000` навантажує **CPU, фрагментацію/реасемблінг і memcpy**, а не RAM. Пам'ять навантажується socket-буферами (`-w`) і паралельними потоками (`-P`), а не розміром дейтаграми.
**Застереження:** `-b 3G` з методички випадково опинилося на 86% від реальної стелі 3.56 Гбіт/с, тобто оригінальний «CPU-тест» системи не насичував. Саме тому в кроках задано `-b 10G`.

---

### TC-11. Відгук системи під навантаженням: кількісна метрика замість «чи реагує консоль»

| | |
|---|---|
| **Рівень** | Системний |
| **Тип** | Надійність / деградація обслуговування |
| **Пріоритет** | Високий |

**Кроки:**

```bash
# A. Базова лінія (БЕЗ навантаження), хвости, а не середнє
multipass exec qa-lab -- sudo ip netns exec pc3 ping -i 0.01 -c 3000 -q 10.0.0.1
multipass exec qa-lab -- bash -c 'for i in $(seq 1 5); do /usr/bin/time -f %e ls -R /usr >/dev/null; done' 2>&1
multipass exec qa-lab -- vmstat 1 5 | awk 'NR>2 {print "runq="$1, "steal="$NF}'

# B. Під навантаженням (найдорожчий режим — малі дейтаграми, див. TC-10)
multipass exec qa-lab -- sudo systemd-run --unit=u7 --collect iperf -s -u -l 1000
multipass exec qa-lab -- sudo bash -c 'nohup ip netns exec pc2 iperf -c 10.0.0.1 -u -b 10G -l 1000 -t 180 >/tmp/load.log 2>&1 &'
sleep 20
multipass exec qa-lab -- sudo ip netns exec pc3 ping -i 0.01 -c 3000 -q 10.0.0.1
multipass exec qa-lab -- bash -c 'for i in $(seq 1 5); do /usr/bin/time -f %e ls -R /usr >/dev/null; done' 2>&1
multipass exec qa-lab -- vmstat 1 5 | awk 'NR>2 {print "runq="$1, "steal="$NF}'
multipass exec qa-lab -- mpstat -P ALL 1 3 | grep all
multipass exec qa-lab -- sudo pkill -x iperf; multipass exec qa-lab -- sudo systemctl stop u7
```

**Метрика:** **p99 і max** RTT ICMP (не avg!), % втрат ping; медіана часу виконання фіксованої команди `ls -R /usr` з 5 повторів; довжина черги виконання (`vmstat`, колонка `r`); `%steal`.

**Критерій проходження (пороги фіксуються заздалегідь):** ping loss = 0%; **p99 RTT під навантаженням зростає не більше ніж у 3 рази** відносно базової лінії; медіана часу команди зростає не більше ніж у 3 рази; сесія керування не розривається; `%idle ≤ 5%` (інакше навантаження не створено і тест недійсний).
**FAIL:** зростання p99 на порядок → оформлюється як дефект продуктивності «відсутність ізоляції ресурсів між трафіковим навантаженням і рештою системи», з підтвердженням через `mpstat` і `vmstat r`.

**Доказ і обґрунтування заміни метрики (виміряно):** наївний варіант методики (`ping -c 20 -i 0.2`, дивитись avg) на цьому стенді дає **хибний результат**: ping pc3 → PC1 у спокої `avg 0.062 ms`, під навантаженням `-l 65000` `avg 0.041 ms`, під `-l 1000` `avg 0.047 ms` — тобто **затримка під навантаженням НИЖЧА**, бо CPU виходить із idle-станів і не платить за вихід з C-state. Двадцять пакетів ловлять лише середнє й не бачать хвостів, тому висновок «система відгукується нормально» з них робити не можна. Звідси `-i 0.01 -c 3000` і звітування p99/max. Контекст: під навантаженням `%idle=0.50` на обох vCPU, вільного CPU для інтерактивних задач практично не лишається.

---

### TC-12. Стабільність пропускної здатності в часі (300 с) з коректним графіком

| | |
|---|---|
| **Рівень** | Системний |
| **Тип** | Надійність / тривалий прогін |
| **Пріоритет** | Середній |

> **Термінологія:** це **не** MTBF. 30-секундний (і навіть 300-секундний) прогін не має стосунку до mean time between failures; у звіті вживається назва «тест стабільності пропускної здатності в часі».

**Кроки:**

```bash
multipass exec qa-lab -- df -h /                         # >= 1 GB, інакше tee обірве прогін по SIGPIPE
multipass exec qa-lab2 -- sudo systemd-run --unit=t2 --collect iperf -s
multipass exec qa-lab -- bash -c 'sar -u -n DEV 1 320 -o /tmp/sar_r1.bin >/dev/null 2>&1 &'

multipass exec qa-lab -- bash -c 'iperf -c 192.168.252.9 -i 1 -t 300 -y C | tee /tmp/tcp_r1.csv'

# Парсер, сумісний з iperf 2.1.9: 4 знаки після коми + відкидання підсумкового рядка + warm-up
multipass exec qa-lab -- bash -c \
 "awk -F, '{split(\$7,t,\"-\"); if (t[2]-t[1]<=1.5 && t[1]+0>=5) print t[1], \$9/1e9}' /tmp/tcp_r1.csv > /tmp/r1.dat; wc -l /tmp/r1.dat"

multipass exec qa-lab -- bash -c \
 "gnuplot -e \"set terminal png size 1200,500; set output '/tmp/tcp_r1.png'; \
   set title 'TCP stability, PC1 -> qa-lab2, 300 s'; set xlabel 'time, s'; set ylabel 'Gbit/s'; \
   set yrange [0:*]; set grid; stats '/tmp/r1.dat' using 2 nooutput; \
   plot '/tmp/r1.dat' u 1:2 w l lw 1 t 'per-second', STATS_median w l lw 2 t 'median'\""
multipass exec qa-lab -- ls -la /tmp/tcp_r1.png

# Дрейф: медіана перших 100 с проти останніх 100 с
multipass exec qa-lab -- bash -c \
 "awk '\$1<105' /tmp/r1.dat | sort -k2 -n | awk '{v[NR]=\$2} END{print \"first100_median=\", v[int(NR/2)]}'; \
  awk '\$1>200' /tmp/r1.dat | sort -k2 -n | awk '{v[NR]=\$2} END{print \"last100_median=\", v[int(NR/2)]}'"
multipass exec qa-lab -- bash -c 'sadf -d /tmp/sar_r1.bin -- -u | tail -5'
multipass exec qa-lab2 -- sudo systemctl stop t2
# Повторити 3 рази підряд
```

**Метрика:** медіана per-second ряду; p5/p95; дрейф між першою та останньою третиною; `%steal`; кількість прогонів по 300 с, завершених без розриву.

**Критерій проходження:** `wc -l /tmp/r1.dat` = 295 (300 − 5 с warm-up), жодного втраченого інтервалу; **медіана останніх 100 с відрізняється від медіани перших 100 с не більше ніж на 10%**; `%steal ≈ 0`; у виводі немає `Connection reset by peer` / `write failed`; файл PNG створено (> 5000 Б); **на графіку є лінія медіани, вісь Y починається з нуля, підсумковий рядок iperf у ряд не потрапив**; 3 прогони поспіль завершені без розриву.
**FAIL:** прогін завершився раніше `-t` → інцидент, розслідується окремо, **не усереднюється** з рештою.

**Доказ (виміряно):** ланцюжок iperf → awk → gnuplot 6.0 перевірено наскрізь (створено PNG 27 330 Б). Два дефекти оригінального скрипта методички, які виправляє цей кейс: (1) у iperf 2.1.9 формат інтервалу змінився на 4 знаки (`0.0000-1.0000 sec`), і підсумковий рядок `0.0000-300.0000` потрапляє в графік артефактною точкою — звідси фільтр `t[2]-t[1]<=1.5`; (2) при заповненому `/` прогін `iperf -t 10 | tee` обірвався на 7.38 с через SIGPIPE, тоді як без конвеєра відпрацював повністю — звідси `df -h /` першим кроком. Інцидент такого типу вже спостерігався: прогін із `-t 10` завершився на `0.0000-3.8859 sec` і без перевірки тривалості був би усереднений разом з рештою. `sar`/`sadf` і gnuplot 6.0 на стенді присутні.

---

### TC-13. «У TCP 0% втрат» — артефакт iperf2; чутливість методики до втрат (netem loss 1%)

| | |
|---|---|
| **Рівень** | Інтеграційний |
| **Тип** | Негативний / методологічний |
| **Пріоритет** | Високий |

**Кроки:**

```bash
# 1. Довести, що iperf2 у режимі TCP взагалі не має поля втрат
multipass exec qa-lab -- sudo systemd-run --unit=t1 --collect iperf -s
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -i 1 -t 10 | grep -ciE "lost|retr"   # 0
multipass exec qa-lab -- sudo systemctl stop t1

# 2. Чим вимірювати насправді
multipass exec qa-lab -- sudo systemd-run --unit=i3s --collect iperf3 -s -p 5201
multipass exec qa-lab -- sudo nstat -n
multipass exec qa-lab -- sudo ip netns exec pc2 iperf3 -c 10.0.0.1 -t 20 -i 1 -O 5
multipass exec qa-lab -- sudo nstat | grep -E "TcpRetransSegs|TcpExtTCPLostRetransmit|TcpOutSegs"
multipass exec qa-lab -- sudo ip netns exec pc2 bash -c \
 'iperf3 -c 10.0.0.1 -t 20 -i 1 >/dev/null & sleep 5; ss -ti dst 10.0.0.1 | grep -E "cwnd|retrans|rtt"; wait'

# 3. Внести контрольовану втрату і перевірити чутливість вимірювання
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc add dev veth-a1 root netem loss 1%
multipass exec qa-lab -- sudo nstat -n
multipass exec qa-lab -- sudo ip netns exec pc2 iperf3 -c 10.0.0.1 -t 20 -i 1 -O 5
multipass exec qa-lab -- sudo nstat | grep -E "TcpRetransSegs"

# 4. TEARDOWN
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc del dev veth-a1 root
multipass exec qa-lab -- sudo systemctl stop i3s
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc show dev veth-a1   # підтвердити зняття
```

**Метрика:** наявність поля втрат у виводі iperf2 TCP; `Retr` (iperf3); `TcpRetransSegs`, `TcpExtTCPLostRetransmit`; `cwnd`/`ssthresh`/`rtt` з `ss -ti`; падіння goodput після внесення netem.

**Критерій проходження:** показано, що iperf2 у режимі TCP не друкує ані втрат, ані ретрансмісій, тому **відсутність такого рядка не є доказом відсутності втрат** і фраза «TCP показав 0% втрат» некоректна за визначенням. Після `netem loss 1%`: goodput падає, `Retr > 0` і `TcpRetransSegs` зростає пропорційно — це доводить, що методика **взагалі здатна побачити втрати**.
**FAIL:** `Retr` залишився нульовим при `netem loss 1%` → вимірювання TCP на цьому стенді визнається нечутливим і непридатним для висновків про надійність.

**Доказ (виміряно):** у виводі `iperf -c 10.0.0.1 -t 10 -i 5` присутні лише колонки Interval / Transfer / Bandwidth; службовий рядок `(icwnd/mss/irtt=14/1448/42)` показує, що інструмент має дані про стан TCP, але не виводить їх у звіт. iperf3 3.16 на стенді працює і друкує колонку `Retr`: на опорному тракті `Retr=1238` при 3.45 Гбіт/с, на veth `Retr=523` при 13.9 Гбіт/с. `net.ipv4.tcp_congestion_control = cubic`.

---

### TC-14. Відсутність керування потоком у UDP: UDP витісняє TCP на спільному вузькому місці

| | |
|---|---|
| **Рівень** | Інтеграційний |
| **Тип** | Функціональний (властивість протоколу) / конкурентне навантаження |
| **Пріоритет** | Середній |

**Кроки:**

```bash
# Створити справжнє вузьке місце (на veth його немає)
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc add dev veth-a1 root netem rate 100mbit

multipass exec qa-lab -- sudo systemd-run --unit=t1 --collect iperf -s          # TCP, порт 5001
multipass exec qa-lab -- sudo systemd-run --unit=u8 --collect iperf -s -u -l 1472 -p 5002

# A. TCP сам по собі
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -t 30 -i 5

# B. TCP + UDP одночасно на тому самому вузькому місці
multipass exec qa-lab -- sudo bash -c \
 'ip netns exec pc2 iperf -c 10.0.0.1 -u -b 200M -l 1472 -p 5002 -t 30 >/tmp/udp_cc.log 2>&1 &'
multipass exec qa-lab -- sudo ip netns exec pc2 iperf -c 10.0.0.1 -t 30 -i 5
multipass exec qa-lab -- cat /tmp/udp_cc.log
multipass exec qa-lab -- sudo journalctl -u u8 -o cat --no-pager | tail -3
multipass exec qa-lab -- sudo ip netns exec pc2 tc -s qdisc show dev veth-a1

# TEARDOWN
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc del dev veth-a1 root
multipass exec qa-lab -- sudo systemctl stop t1 u8
multipass exec qa-lab -- sudo ip netns exec pc2 tc qdisc show dev veth-a1
# Контрольний прогін TC-03 для підтвердження повернення стенда у вихідний стан
```

**Метрика:** goodput TCP наодинці проти goodput TCP у присутності UDP (Мбіт/с); частка смуги, яку забрав UDP; `dropped` у `tc -s qdisc`; % втрат UDP.

**Критерій проходження:** на спільному вузькому місці 100 Мбіт/с TCP **суттєво поступається** смугою (очікувано > 50% деградації), тоді як UDP утримує близький до заданого `-b` темп і топить чергу; `tc -s qdisc` показує зростання `dropped`. Це і є найважливіша практична відмінність протоколів: TCP реагує на перевантаження зменшенням cwnd, UDP — не реагує взагалі.
**Трактування для звіту:** витіснення TCP не є дефектом стенда — це **конструктивна властивість UDP** (відсутність flow control і congestion control). Дефектом було б інше: крах сервера, неприйняття наступного клієнта, або втрати > 1% при offered rate нижче точки насичення.
**FAIL:** TCP і UDP ведуть себе однаково (означає, що вузьке місце не створено й тест недійсний); `tc qdisc` не знято після тесту.

**Доказ (виміряно / обґрунтування):** на veth без `netem` вузького місця не існує (RTT 0.021–0.044 мс, 56–95 Гбіт/с), тому конкуренція протоколів принципово не спостерігається — звідси обов'язковий крок із `netem rate 100mbit`. Що конкуренція реальна, підтверджує випадкове спостереження на стенді: паразитний потік [2] (326 351 дейтаграма, 31% втрат) підмішався у `[SUM]` сервера й спотворив зведені дані іншого прогону.

---

## 4. Зведена таблиця покриття

| ID | Назва (скорочено) | Рівень | Тип | Пріоритет |
|---|---|---|---|---|
| TC-01 | Цілісність прогону (воротар) | Інструментальний | Негативний / QA даних | Критичний |
| TC-02 | TCP handshake/teardown + refused, офлоади off | Компонентний | Функціональний +/− | Високий |
| TC-03 | Базова лінія TCP: медіана, CoV, Retr | Інтеграційний | Продуктивність | Критичний |
| TC-04 | Валідність тракту (veth / VM / NAT) + conntrack | Інтегр. + системний | Архітектурний | Високий |
| TC-05 | Пастка дефолтних 1 Мбіт/с UDP | Інтеграційний | Негативний | Критичний |
| TC-06 | Неузгоджений `-l`: заниження ×45 | Інтеграційний | Негативний / конфіг. | Критичний |
| TC-07 | Фрагментація `-l 65000`: 44 фрагменти | Компонентний | Граничний | Високий |
| TC-08 | Rate sweep + локалізація втрат (RcvbufErrors) | Інтегр. + системний | Навантажувальний | Критичний |
| TC-09 | Чесне порівняння TCP vs UDP | Інтеграційний | Продуктивність | Високий |
| TC-10 | CPU: великі vs малі дейтаграми, нормування | Системний | Стрес | Критичний |
| TC-11 | Відгук системи: p99 RTT, час команди | Системний | Надійність | Високий |
| TC-12 | Стабільність 300 с + gnuplot | Системний | Надійність | Середній |
| TC-13 | «0% втрат у TCP» — артефакт; netem loss | Інтеграційний | Негативний / метод. | Високий |
| TC-14 | UDP витісняє TCP (netem rate) | Інтеграційний | Конкурентне навант. | Середній |

**Трасування до вимог методики курсу:**

| Пункт методики | Покрито кейсом | Поправка |
|---|---|---|
| `iperf -s` / `iperf -c <ip>` | TC-03, TC-04 | ≥5 повторів, медіана, warm-up |
| `iperf -c <ip> -i 1` | TC-03, TC-12 | парсер під формат 2.1.9 |
| `iperf -s -u` / `iperf -c -u` | TC-05, TC-06, TC-08, TC-09 | обов'язкові `-b` і узгоджений `-l` |
| MTBF-скрипт + `\| tee` + gnuplot | TC-12 | перейменовано на «стабільність», 300 с, `df -h /` перед `tee` |
| `-t 500 -b 70G -l 65000` (нібито RAM) | TC-07, TC-08, TC-10 | `-b 70G` → rate sweep; `-t 500` → 30 с; теза про RAM спростована |
| `-t 360 -b 3G -l 1000` (CPU) | TC-10 | `-b` піднято вище стелі 3.56 Гбіт/с |
| «чи відгукується консоль / вебкамера» | TC-11 | замінено вимірюваним еквівалентом (p99 RTT + час команди) |
| *(додано понад методику)* | TC-02, TC-04, TC-13, TC-14 | протокольна коректність, NAT з ЛР3, чутливість до втрат, конкуренція протоколів |

---

## 5. Випадки, виключені з плану, і чому

| Виключений кейс | Причина (перевірено командою) |
|---|---|
| **Перевірка вебкамери / периферії під навантаженням** | `ls /dev/video*` → `No such file or directory`. У multipass VM немає проброшеного USB/UVC-пристрою, `v4l2-ctl` і `ffmpeg` не встановлені. Потрібен фізичний цільовий пристрій. **Замінено на TC-11.** |
| **Перевірка «чи реагує екран / графічна консоль»** | `echo $DISPLAY` порожній, `/usr/bin/X*` відсутній, GUI/Wayland-сесії немає. Суб'єктивна перевірка невимірювана за визначенням. **Замінено на TC-11.** |
| **Line-rate 1 GbE, `Speed`/`Duplex`, лічильники кадрів NIC, імітація обриву лінка** | `ethtool enp0s1` → `Speed: Unknown!`, `Duplex: Unknown! (255)`, `Port: Other`, `Supported link modes: Not reported`, драйвер virtio_net. Номінальної смуги каналу не існує, критерій «90% від 1 Гбіт/с» не має сенсу (виміряно 2.7–95 Гбіт/с залежно від шляху). Апаратних лічильників `drop/error/pause` у virtio немає. Крім того, `ip link set enp0s1 down` відключить керуючу сесію multipass. Потрібен стенд із двома фізичними вузлами. |
| **Справжній MTBF (десятки годин безперервної роботи)** | Орендована VM, спільний хост із 4 іншими multipass VM, непрогнозований `%steal`. У плані залишено тільки вимірюваний сурогат — TC-12 (3 × 300 с). |
| **`-t 500 -b 70G` у повному обсязі** | ~1 ТБ трафіку і ~8.5 хв 100% CPU на 2 vCPU; підвищує ризик таймауту `multipass exec` і нічого не додає до висновку. Скорочено до 30 с зі збереженням усіх критеріїв. |
| **Ізоляція «навантаження від трафіку» vs «навантаження від самого iperf»** | 2 vCPU спільні для клієнта, сервера, мосту й вимірювальних інструментів. Розділити внески неможливо; у TC-10 частково пом'якшено через `taskset`, але повне розділення потребує окремих фізичних вузлів. |
| **IPv6, PMTUD, UDP checksum, TIME_WAIT/вичерпання портів, bbr vs cubic** | Корисні, але виходять за обсяг ЛР і за 14 кейсів. Зафіксовано в «Ризиках» як свідому прогалину покриття. |

---

## 6. Ризики та обмеження стенда

### 6.1 Блокуючі ризики (усуваються до прогону)

| # | Ризик | Доказ | Дія |
|---|---|---|---|
| Р1 | **Заповнена коренева ФС** зриває прогони непомітно | `/dev/sda1 8.7G`, вільно 24 KB через залишений `/tmp/tcp_session.pcap` на 5 376 971 496 Б; наслідки: `iperf \| tee` обірвався на 7.38 с замість 10 (SIGPIPE), `journald: No space left on device`, транзієнтні юніти з iperf-серверами самочинно зупинялись → клієнт отримував `Connection refused` | `df -h /` першим кроком TC-01; звільнити ≥ 2 GB; для захоплень завжди `tshark -a filesize:102400 -a files:5` |
| Р2 | **Паралельна активність інших сесій на стенді** спотворює числа | Виявлено сторонній `bash -c for i in 1 2 3 4; do timeout 30 iperf -c 192.168.252.9 ...` і паразитний потік [2] у `[SUM]` сервера (31% втрат, 326 k дейтаграм/с); частково пояснює розкид 9.7 ↔ 92.3 Гбіт/с | `pgrep -a iperf` порожній на обох VM перед кожним заліковим виміром (П8) |
| Р3 | **Увімкнені офлоади** роблять недійсними висновки про сегментацію | У дампі `35057 кадрів × 65226 Б` проти `2547 × 1514 Б` при оголошеному `MSS=1460` | Крок 1 TC-02; у звіті жодних висновків про розмір сегмента з дампів, знятих з увімкненим TSO/GSO/GRO |

### 6.2 Методологічні обмеження (фіксуються у звіті, не усуваються)

1. **veth/bridge не є мережею.** Пакети не виходять за межі одного ядра; на veth увімкнено TSO/GSO і штучно декларується `Speed: 10000Mb/s`. 56–95 Гбіт/с — це швидкість `memcpy` між двома сокетами, планувальник і softirq, а не Ethernet-сегмент. Будь-яке речення «пропускна здатність мережі склала N Гбіт/с», отримане на цьому шляху, є хибним за побудовою. Опорна «мережева» база — PC1 ↔ qa-lab2: **2.62–4.48 Гбіт/с, irtt 349–685 мкс**.
2. **Генератор і приймач конкурують за ті самі 2 vCPU.** Під навантаженням `%idle=0.50`, `%sys=71.26`, `%soft=26.65`; 4 паралельні потоки дають лише ×1.25 сумарної смуги замість ×4 — однозначно CPU-bound. Кожен результат має нести позначку «обмежено CPU» або «обмежено трактом» з підтверджуючими лічильниками.
3. **Усі «втрати» на цьому стенді — переповнення приймального сокет-буфера.** `net.core.rmem_max = 212992` (208 КБ), що менше за 4 дейтаграми по 65 000 Б. Жодного кадру мережа не втратила (`rx_dropped=0`, `softnet_dropped` не зростає). Виміряне «% втрат» характеризує розмір буфера і швидкість споживача, а не якість каналу.
4. **Джитер 0.001–0.016 мс на veth — це шум планувальника**, а не джитер передачі. Жодних висновків про QoS із нього робити не можна.
5. **Фон не контролюється повністю.** На хості одночасно працюють ще 4 multipass VM (mywebapp-db/obs/worker, qa-lab2). `%steal` у виконаних прогонах дорівнював 0.00 — це зафіксовано як базовий рівень; будь-який прогін із `%steal > 0` перезнімається.
6. **qa-lab2 удвічі слабший** за qa-lab (1 vCPU, 951 MB RAM, `/` 4.8G), тому на опорному тракті вузьким місцем є саме він. Планку в критеріях задано з цим запасом.
7. **Зміна середовища, внесена під час підготовки:** на qa-lab2 було встановлено `iperf`/`iperf3` (їх не було з коробки, без них TC-04 і TC-09 неможливі). Усі тимчасові iperf-сервери зупинено, тимчасові файли прибрано, `sysctl` не правився.

### 6.3 Прогалини покриття (чесно зазначити у висновках)

Не перевіряються в цьому плані, хоч і є механізмами транспортного рівня: керування перевантаженням (крива `cwnd`, порівняння cubic/bbr/reno), fast retransmit / SACK / RTO, вплив RTT і BDP (`netem delay` + `-w`), flow control і ZeroWindow, Nagle / delayed ACK, напіввідкриті з'єднання, TIME_WAIT і вичерпання портів, fairness паралельних потоків `-P`, двонапрямний трафік `-d`, переупорядкування пакетів (`netem reorder`), PMTUD і DF-біт, UDP checksum, IPv6 (інший дефолтний `-l` = 1450 і фрагментація лише на джерелі). Частково закрито: TC-13 торкається ретрансмісій, TC-14 — конкуренції протоколів.

### 6.4 Зафіксована конфігурація стенда (розділ «Конфігурація» звіту)

```
kernel 6.8.0-147-generic aarch64, nproc=2, RAM 1955 MB, swap=0
net.core.rmem_max=212992, net.core.rmem_default=212992   (iperf: "UDP buffer size: 208 KByte (default)")
net.ipv4.tcp_congestion_control=cubic
net.netfilter.nf_conntrack_max=65536, nf_conntrack_udp_timeout=30
MTU br0 / veth = 1500; MSS у TCP-сесії = 1448; icwnd = 14; irtt veth = 21–44 мкс
iperf 2.1.9 (порт 5001), iperf3 3.16 (порт 5201) — можна тримати паралельно
Дефолтна смуга UDP-клієнта в обох інструментах: 1 Мбіт/с; дефолтний -l для IPv4: 1470 Б
```

**Технічні зауваження до виконання:** `ip netns exec` потребує root — усі команди для pc2/pc3 ідуть через `sudo`. Звичайний `&`/`nohup` у неінтерактивній сесії `multipass exec` гине разом із сесією, тому сервери запускаються через `systemd-run --unit=... --collect`, а їхні звіти читаються з `journalctl -u <unit> -o cat`. Зупинка — `pkill -x iperf` (саме `-x`: `pkill -f "iperf -s"` уб'є і власну оболонку). У `-y C` поле 7 — інтервал, поле 8 — байти, поле 9 — біт/с; підсумковий рядок має довший інтервал і завжди відсікається фільтром.