# Dicta — notas para Claude

App de dictado por voz para Mac, de un solo archivo (`Dicta.swift`). `README.md` explica qué es y cómo se instala.

## Cómo funciona

⌥ Espacio (atajo global por Carbon; mantener más de 1 s = soltar para terminar) → graba a 16 kHz → `whisper-server` de Homebrew en `127.0.0.1:8178` con `modelos/ggml-large-v3-turbo-q5_0.bin` y detección de voz silero → reemplazos forzados de `vocabulario.txt` → `claude -p` en stream-json corrige el texto con `instrucciones.md` → se pega con ⌘V. Esc cancela.

`claude` se arranca y se calienta al empezar a grabar, con `MAX_THINKING_TOKENS=0`. Sin eso cada dictado tarda de 6 a 12 s en vez de 2 a 3.

Mientras se dicta, pausa lo que esté sonando y lo reanuda al terminar.

## Reglas que no se rompen

- **No guardar nada.** Ni audios ni el texto de los dictados. El wav va a una carpeta temporal y se borra al transcribir; no hay historial. Saúl lo pidió así («no quiero que guardes nada»). No agregues guardado, historial ni «reintentar último audio» sin que lo pidan.
- **`dicta.log` solo lleva tiempos y conteo de palabras**, nunca contenido.
- **La carpeta vive en `~/Proyectos/dictado`.** La app la busca ahí (o en la variable `DICTA_HOME`).
- **No toques la firma en `build.sh`.** Firma ad-hoc con requisito fijo `designated => identifier "com.saul.dicta"`: así macOS conserva los permisos de Accesibilidad y Micrófono entre recompilaciones. Sin eso, cada recompilación obliga a la persona a darlos otra vez.

## Instalar en una computadora nueva

1. Clonar en `~/Proyectos/dictado` y correr `./instalar.sh`. Si falla, dice qué falta; resuélvelo y vuelve a correrlo.
2. Los permisos de Micrófono y Accesibilidad los da la persona, no tú. Dile dónde están y espera.
3. Si la computadora no es de Saúl: pregunta el nombre de la persona y los nombres propios, marcas y términos que más dicta. Reescribe `vocabulario.txt` con ellos y cambia «Saúl» por su nombre en `instrucciones.md`. Los ejemplos de `instrucciones.md` usan términos de Saúl; cámbialos por los de la persona.
4. Prueba real: pídele que dicte una frase con ⌥ Espacio en cualquier campo de texto y confirma que se pegó.

## Probar sin interfaz

```
~/Applications/Dicta.app/Contents/MacOS/Dicta --autoprueba audio.wav [--habla 8] [--sin-claude]
~/Applications/Dicta.app/Contents/MacOS/Dicta --captura salida.png --estado hablando|silencio|puliendo
```

## Después de cambiar el código

`./build.sh --abrir` compila, instala en `~/Applications/Dicta.app` y abre. Cierra la Dicta que esté corriendo. Si el registro dice «accesibilidad no» después de recompilar: `tccutil reset Accessibility com.saul.dicta` y que la persona la active otra vez.
