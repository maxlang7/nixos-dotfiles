{ ... }:
{
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;

    initContent = ''
      if [[ $TERM_PROGRAM == ghostty ]]; then
        PROMPT='%n@%F{red}%m%f:%~/ > '
      fi
    '';

    history = {
      append = true;
      extended = true;
      expireDuplicatesFirst = true;
      ignoreDups = true;
      ignoreSpace = true;
      save = 1000000;
      share = true;
      size = 1000000;
    };
  };
}
