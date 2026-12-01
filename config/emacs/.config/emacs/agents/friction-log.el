;; -*- lexical-binding: t -*-
;;; agents/friction-log.el --- Compatibility shim loading `agents/udo.el'

(load (expand-file-name "udo.el" (file-name-directory (or load-file-name buffer-file-name))) nil t t)
(provide 'agents-friction-log)
;;; agents/friction-log.el ends here
