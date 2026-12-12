# GolDash: como instalar no iPhone (sem Mac, grátis)

## 1. Gerar o app no GitHub (só na primeira vez e quando mudar o código)
1. Crie uma conta em https://github.com e um repositório novo, por exemplo `goldash`.
   Pode ser **privado**.
2. Na página do repositório, clique em **"uploading an existing file"** e arraste:
   - o arquivo `project.yml`
   - a pasta `GolDash` (com os 3 arquivos `.swift`)
   Clique em **Commit changes**.
3. O arquivo de compilação fica numa pasta oculta, que o upload costuma ignorar. Crie ele à mão:
   **Add file → Create new file**, com o nome `.github/workflows/build.yml`, e cole
   o conteúdo do arquivo `build.yml` desta pasta. Clique em **Commit changes**.
4. Abra a aba **Actions**. A compilação "Gerar app (IPA)" começa sozinha e leva uns 5 minutos.
   Quando ficar verde ✓, clique nela e baixe **GolDash-ipa** lá embaixo, em *Artifacts*.
   Descompacte o zip: dentro está o `GolDash.ipa`.
   Se ficar vermelho ✗, abra o erro e mande um print.

## 2. Instalar pelo Windows com o Sideloadly
1. Instale o **iTunes** e o **iCloud** pela versão do site da Apple
   (apple.com/itunes), **não** pela Microsoft Store.
2. Instale o **Sideloadly** (sideloadly.io).
3. Ligue o iPhone no PC pelo cabo e toque em "Confiar" no iPhone.
4. No Sideloadly, arraste o `GolDash.ipa`, digite seu Apple ID e clique em **Start**.
   Dica: use um Apple ID secundário se preferir.
5. No iPhone:
   - **Ajustes → Privacidade e Segurança → Modo de Desenvolvedor → ativar**. O iPhone reinicia.
   - **Ajustes → Geral → VPN e Gerenciamento de Dispositivo → confiar** no seu Apple ID.

⚠️ Com Apple ID grátis o app **expira em 7 dias**. Para renovar, conecte no PC e clique em
Start de novo no Sideloadly. Os ajustes salvos no app continuam.

## 3. No carro
1. Ignição ligada, adaptador plugado. **Feche o Car Scanner antes.**
2. No GolDash, toque em **Conectar ao OBD2** e escolha o adaptador.
3. Toque em **Abrir janela flutuante** e abra o Google Maps. A janelinha fica por cima.
   - Arraste a janela para o canto que quiser.
   - Belisque para mudar o tamanho.
   - Arraste para a lateral da tela para esconder (fica uma "aba" pra puxar de volta).

## Problemas comuns
- **Não aparece o adaptador:** feche o Car Scanner e desligue/ligue o Bluetooth.
- **Conecta mas fica "--":** abra o **Log de comunicação** no app e mande um print.
- **Barra laranja no topo da janela:** o adaptador não está conectado.
- **Motor 1.6:** troque `displacement = 1.0` por `1.6` no `OBD.swift` (só afeta o km/L).
