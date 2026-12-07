#!/usr/bin/env python3
"""Resolve um nome .local por mDNS sem avahi no computador (teste em VM da imagem pronta, image/testar-vm.sh).

    image/mdns-resolver.py minha-automacao.local [IP-da-interface] [segundos] [destino]

Manda a pergunta A (com o bit de resposta unicast) para 224.0.0.251:5353 pela interface do IP dado e imprime o
IPv4 da primeira resposta. Com `destino` (IP), a pergunta mDNS vai direto para a porta 5353 dele (unicast legado,
RFC 6762 §6.7): serve quando o firewall do computador descarta a resposta a uma pergunta multicast (zona libvirt
do firewalld na virbr0). Sai 1 sem resposta.
"""
import socket
import struct
import sys
import time

nome = sys.argv[1].rstrip(".")
interface = sys.argv[2] if len(sys.argv) > 2 else "0.0.0.0"
limite = float(sys.argv[3]) if len(sys.argv) > 3 else 3.0
destino = sys.argv[4] if len(sys.argv) > 4 else "224.0.0.251"

pergunta = struct.pack("!HHHHHH", 0, 0, 1, 0, 0, 0)
pergunta += b"".join(bytes([len(p)]) + p.encode() for p in nome.split(".")) + b"\0"
pergunta += struct.pack("!HH", 1, 0x8001)  # A, IN + QU

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(interface))
s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
s.bind((interface, 0))
s.settimeout(0.5)


def ler_nome(dados, i):
    partes = []
    while True:
        n = dados[i]
        if n == 0:
            return ".".join(partes), i + 1
        if n & 0xC0 == 0xC0:
            p = struct.unpack("!H", dados[i:i + 2])[0] & 0x3FFF
            resto, _ = ler_nome(dados, p)
            return ".".join(partes + [resto]), i + 2
        partes.append(dados[i + 1:i + 1 + n].decode(errors="replace"))
        i += 1 + n


fim = time.time() + limite
while time.time() < fim:
    s.sendto(pergunta, (destino, 5353))
    try:
        while True:
            dados, _ = s.recvfrom(9000)
            _, _, qd, an, ns, ar = struct.unpack("!HHHHHH", dados[:12])
            i = 12
            for _ in range(qd):
                _, i = ler_nome(dados, i)
                i += 4
            for _ in range(an + ns + ar):
                rnome, i = ler_nome(dados, i)
                tipo, _, _, tam = struct.unpack("!HHIH", dados[i:i + 10])
                i += 10
                if tipo == 1 and tam == 4 and rnome.lower() == nome.lower():
                    print(socket.inet_ntoa(dados[i:i + 4]))
                    sys.exit(0)
                i += tam
    except socket.timeout:
        pass
sys.exit(1)
