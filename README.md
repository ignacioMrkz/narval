<p align="center"><img src="docs/narval.png" width="220" alt="Narval, una foca narval con un anillo en el cuerno"></p>

<h1 align="center">Narval</h1>
<p align="center"><b>Habla a tu anillo. Tu idea ya está en camino.</b><br>App de iPhone para el anillo grabador SR116 · <a href="README.en.md">English</a></p>

Cuatro toques en el anillo, hablas y otros cuatro toques. Narval recoge la nota, la convierte en texto **dentro del iPhone** y se la manda a tu bot.

<p align="center"><img src="docs/escucha.gif" width="240" alt="La foca aplaude mientras hablas"> <img src="docs/pesca.gif" width="240" alt="La foca trae tu nota nadando"></p>

## Por qué existe

Hay anillos con micrófono, sensores, Bluetooth y batería que cuestan unos 15 €. El hardware está bien. Lo que les falta es software que les dé vida.

Así que cogimos uno y nos hicimos una pregunta: **¿hasta dónde llega un anillo barato si le cambias la app?**

Bastante más lejos de lo que parece.

## Qué hace

- **Notas de voz.** Se bajan solas y quedan guardadas en el iPhone.
- **Transcripción local.** El audio no sale del teléfono.
- **Títulos y resúmenes** con el modelo de Apple, también en el dispositivo, si está disponible.
- **Tu bot.** Envía el texto a cualquier webhook: un agente, una automatización, lo que quieras.
- **Sin red no pasa nada.** Las notas esperan en una cola y salen cuando vuelve la conexión.
- **Salud.** Pasos, pulso, oxígeno y una estimación del sueño, con historial.
- **Una foca** en la Dynamic Island que aplaude mientras hablas y te trae la nota nadando.

## Cómo lo conseguimos

Empezó con un anillo de regalo, un MacBook y un viaje por China.

**Primero, escucharlo.** Antes de escribir una sola pantalla hablamos con el anillo desde un portátil, paquete a paquete. La primera victoria fue una nota de 27,6 segundos: 1.380 tramas de audio y ni una rota.

**Luego, no perder nada.** Una nota de voz es una idea que ya no vas a repetir. La regla de Narval es simple: **nada se borra del anillo hasta que está a salvo en el iPhone.** Si falta un paquete, no se guarda a medias ni se borra: se vuelve a pedir. La primera vez que pasó de verdad, la nota entró entera al segundo intento.

**Después, el susto.** La app parecía colgada. No lo estaba: el anillo se había quedado grabando 30 minutos y los estaba bajando, paquete a paquete, los 7.500. De ahí salieron la barra de progreso, el contador y el aviso a los dos minutos.

**Y al final, la foca.** iOS no deja poner animaciones propias en la Dynamic Island. Pero sí deja poner relojes. Así que dibujamos una fuente cuyos números son bloques opacos y usamos relojes desfasados para destapar doce fotogramas, uno detrás de otro. La foca se mueve porque el sistema cree que está dando la hora.

## Plataformas

| | Estado |
|---|---|
| **iPhone** (iOS 18 o posterior) | Código disponible aquí |
| **Android** | **Coming soon** |

## Instalarla

Todavía no está en la App Store. Necesitas un Mac con Xcode y [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/ignacioMrkz/narval.git
cd narval
brew install xcodegen
TEAM_ID=TU_EQUIPO_DE_APPLE xcodegen generate
open Anillo.xcodeproj
```

Cambia los identificadores `app.anillo.voz116` de `project.yml` por los tuyos, conecta el iPhone y dale a *Run*. Con una cuenta gratuita de Apple, la app caduca a los 7 días y hay que volver a instalarla.

Cierra la app del fabricante antes de usar Narval: las dos compiten por las mismas notas.

### Conectar tu bot

En **Ajustes** pega la URL `https` del webhook y su clave. Cada nota llega así:

```http
POST /tu-webhook
Authorization: Bearer TU_CLAVE
Idempotency-Key: <id de la nota>

{ "id": "…", "text": "Comprar pilas", "context": "Comprar pilas",
  "source": "narval", "recordedAt": "2026-12-15T13:01:48Z", "duration": 17.0 }
```

La clave se guarda en el llavero del iPhone.

## Cómo está hecho

- `Sources/RingCore`: Bluetooth, protocolo, sincronización, audio y cola. Sin dependencias externas.
- `App`: la app, en SwiftUI.
- `Isla`: la Dynamic Island y la fuente de los relojes.
- `tools/foca`: la foca, modelada con matemáticas en un shader de Metal.
- `Sources/ringcheck`: pruebas del núcleo. Necesitan una captura real de un anillo, que no incluimos porque lleva voz.

## Lo que aún no está fino

- Es un prototipo, probado con **un solo anillo** (SR116, firmware 152) y un iPhone 16 Plus.
- Falta validar a fondo la recepción con el iPhone bloqueado.
- Para grabar hacen falta cuatro toques. Queremos mantener pulsado y hablar.
- El sueño es una estimación por movimiento, y los datos de salud son orientativos: no sirven para diagnosticar.
- La app está solo en español.

Proyecto independiente, sin relación con el fabricante del anillo.

---

**by Nacho Márquez** · [ignacio@ruralhackers.com](mailto:ignacio@ruralhackers.com)

¿Tienes un anillo de estos en un cajón, o los fabricas? Escríbeme.
