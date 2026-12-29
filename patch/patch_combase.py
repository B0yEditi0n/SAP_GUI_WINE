#!/usr/bin/env python3
"""Gera combase.dll (32-bit, Wine 11.0) com suporte a COWAIT_DISPATCH_WINDOW_MESSAGES.
Uso: patch_combase.py ORIGINAL SAIDA"""
import sys,struct,hashlib
SHA='8ab971fd23ebf65120f0ff91910480875cf1e7fc9e90e374b8ee6332695cab18'
d=bytearray(open(sys.argv[1],'rb').read())
if hashlib.sha256(d).hexdigest()!=SHA:sys.exit('combase.dll diferente do Wine 11.0 esperado; nada foi gerado')
SITE,CAVE=0xdb10,0x2a050            # RVA == offset de arquivo na secao .text
assert d[SITE:SITE+8]==bytes.fromhex('c744241003006000')
cave=bytes.fromhex('c744241403006000' # flags padrao do PeekMessage (PAINT|SENDMESSAGE)
 '8b45f0' 'f60010' '7408'             # se !(dwFlags & 0x10) -> ret
 'c74424140300f800' 'c3')             # acrescenta PM_QS_POSTMESSAGE
assert not any(d[CAVE:CAVE+len(cave)])
d[SITE:SITE+8]=b'\xe8'+struct.pack('<i',CAVE-SITE-5)+b'\x0f\x1f\x00'
d[CAVE:CAVE+len(cave)]=cave
o=struct.unpack_from('<I',d,60)[0];sec=o+24+struct.unpack_from('<H',d,o+20)[0]
struct.pack_into('<I',d,sec+8,CAVE+len(cave)-0x1000)
d[0x40:0x60]=bytes(32)              # remove a marca "builtin" para o Wine aceitar como override nativo
open(sys.argv[2],'wb').write(d);print('ok',hashlib.sha256(d).hexdigest())
