import requests
from requests.auth import HTTPDigestAuth

# ==========================================
# DATOS ACTUALIZADOS DE TU TERMINAL
# ==========================================
IP_TERMINAL = "192.168.1.100"
USUARIO = "admin"
PASSWORD = "Dantex1200!."  # <-- Pon aquí la clave nueva que creaste
# ==========================================

BASE_URL = f"http://{IP_TERMINAL}"
auth = HTTPDigestAuth(USUARIO, PASSWORD)

def probar_conexion():
    print(f"\n[1/4] Conectando a {BASE_URL}...")
    try:
        r = requests.get(f"{BASE_URL}/ISAPI/System/deviceInfo", auth=auth, timeout=5)
        if r.status_code == 200:
            print("CONEXION EXITOSA. Datos del equipo:")
            print(r.text[:400])
            return True
        elif r.status_code == 401:
            print("ERROR 401: Usuario o contraseña incorrectos.")
        else:
            print(f"Respuesta inesperada (HTTP {r.status_code}): {r.text}")
    except requests.exceptions.ConnectTimeout:
        print("ERROR: Timeout. Verifica que esta PC esté en la red del gimnasio y que 192.168.1.100 responda.")
    except Exception as e:
        print(f"ERROR de conexión: {e}")
    return False

def verificar_hora():
    print("\n[2/4] Verificando hora sincronizada en la terminal...")
    r = requests.get(f"{BASE_URL}/ISAPI/System/time", auth=auth, timeout=5)
    if r.status_code == 200:
        print(r.text[:300])
    else:
        print(f"No se pudo leer la hora (HTTP {r.status_code}).")

def contar_usuarios():
    print("\n[3/4] Consultando socios registrados en la terminal...")
    url = f"{BASE_URL}/ISAPI/AccessControl/UserInfo/Count?format=json"
    r = requests.get(url, auth=auth, timeout=5)
    if r.status_code == 200:
        print("Respuesta:", r.json())
    else:
        print(f"No se pudo consultar el conteo (HTTP {r.status_code}): {r.text}")

def abrir_puerta_prueba():
    print("\n[4/4] Enviando comando para abrir puerta...")
    url = f"{BASE_URL}/ISAPI/AccessControl/RemoteControl/door/1"
    xml_body = "<RemoteControlDoor><cmd>open</cmd></RemoteControlDoor>"
    headers = {"Content-Type": "application/xml"}
    r = requests.put(url, data=xml_body, headers=headers, auth=auth, timeout=5)
    if r.status_code == 200:
        print("PUERTA ABIERTA CON EXITO desde Python.")
    else:
        print(f"Error al abrir puerta (HTTP {r.status_code}): {r.text}")

if __name__ == "__main__":
    if probar_conexion():
        verificar_hora()
        contar_usuarios()
        resp = input("\n¿Deseas probar abrir la puerta ahora mismo? (s/n): ").strip().lower()
        if resp == "s":
            abrir_puerta_prueba()