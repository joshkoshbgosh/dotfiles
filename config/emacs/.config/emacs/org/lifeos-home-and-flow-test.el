;; -*- lexical-binding: t -*-
;;; org/lifeos-home-and-flow-test.el --- ERT tests for quick-bind, friction-log, corfu & lifeos-home

(require 'ert)
(require 'cl-lib)
(require 'keys-quick-bind "quick-bind")
(require 'agents-friction-log "friction-log")
(require 'lifeos-home)

(ert-deftest my/test-quick-bind-persists-and-removes ()
  "Permanent quick-bind activates live in `global-map' and persists cleanly."
  (let* ((tmp-dir (make-temp-file "quick-bind-test-" t))
         (my/quick-bind-file (expand-file-name "user-bindings.el" tmp-dir))
         (orig (keymap-lookup global-map "C-c M-9")))
    (unwind-protect
        (progn
          (my/quick-bind-command #'ignore (kbd "C-c M-9"))
          (should (eq (keymap-lookup global-map "C-c M-9") #'ignore))
          (should (file-exists-p my/quick-bind-file))
          (with-temp-buffer
            (insert-file-contents my/quick-bind-file)
            (should (string-match-p "keymap-set global-map \"C-c M-9\" #'ignore" (buffer-string))))
          (my/quick-unbind-key (kbd "C-c M-9"))
          (should-not (keymap-lookup global-map "C-c M-9"))
          (with-temp-buffer
            (insert-file-contents my/quick-bind-file)
            (should-not (string-match-p "C-c M-9" (buffer-string)))))
      (if orig
          (keymap-set global-map "C-c M-9" orig)
        (keymap-unset global-map "C-c M-9" t))
      (delete-directory tmp-dir t))))

(ert-deftest my/test-friction-capture-and-morning-digest ()
  "Friction capture appends JSONL cleanly and morning digest tracks unread/replies."
  (let* ((tmp-dir (make-temp-file "friction-test-" t))
         (my/friction-state-dir tmp-dir))
    (unwind-protect
        (progn
          (let ((rec (my/friction-capture "Corfu RET accepts unwanted popup")))
            (should (equal (alist-get 'status rec) "pending"))
            (should (file-exists-p (my/friction-queue-file)))
            (should (= (length (my/friction-read-queue)) 1))
            (should (string-match-p "1 parked for tonight" (my/friction-digest-summary))))
          ;; Seed a morning digest item with an async follow-up question
          (my/friction--write-digest
           '(((id . "fr-1")
              (originalNote . "Corfu RET")
              (kind . "fixed")
              (summary . "Unbound RET in corfu-map")
              (howToUse . "Press TAB to accept, C-g to dismiss")
              (acknowledged . :json-false))
             ((id . "fr-2")
              (originalNote . "Startup view")
              (kind . "needs_followup")
              (summary . "Want Week Grid on startup too?")
              (followupQuestion . "Should startup split with Week Grid?")
              (acknowledged . :json-false))))
          (should (= (length (my/friction-unread-digest-items)) 2))
          (should (string-match-p "1 fixed" (my/friction-digest-summary)))
          (should (string-match-p "1 question" (my/friction-digest-summary)))
          ;; Answering follow-up queues reply and acknowledges item
          (my/friction-answer-followup "fr-2" "No, keep it single calm pane")
          (should (= (length (my/friction-unread-digest-items)) 1))
          (should (= (length (my/friction-read-queue)) 2)))
      (delete-directory tmp-dir t))))

(ert-deftest my/test-lifeos-home-snapshot-and-rpc-registration ()
  "LifeOS Home registers all 8 capability-scoped RPCs and builds a valid snapshot."
  (require 'effect-ui-commands)
  (my/lifeos-home-register-handlers)
  (dolist (m '("lifeos.getSnapshot"
               "lifeos.groomField"
               "lifeos.quickDump"
               "lifeos.clockIn"
               "lifeos.clockOut"
               "lifeos.openNode"
               "lifeos.logCare"
               "lifeos.openTool"
               "lifeos.askAdvisorAgent"))
    (should (gethash m effect-ui-commands--custom-handlers)))
  (let ((snap (my/lifeos-home--build-snapshot)))
    (should (alist-get 'fetchedAt snap))
    (should (alist-get 'clarity snap))
    (should (alist-get 'focus snap))
    (should (= (length (alist-get 'rhythm snap)) 5))
    (should (vectorp (alist-get 'groomQueue snap)))
    (should (vectorp (alist-get 'upcoming snap)))))

(ert-deftest my/test-lifeos-dev-watch-and-live-bridge ()
  "Live bridge encodes native JSON, enforces module allowlist, and reads buffers."
  (require 'lifeos-dev-watch)
  (let* ((status-raw (my/live-bridge-status))
         (status (json-parse-string status-raw :object-type 'alist)))
    (should (stringp (alist-get 'emacsVersion status)))
    (should (numberp (alist-get 'frameCount status))))
  ;; Read buffer tail
  (let ((buf (get-buffer-create "*live-bridge-test*")))
    (unwind-protect
        (progn
          (with-current-buffer buf
            (erase-buffer)
            (insert "line1\nline2\nline3\n"))
          (let* ((raw (my/live-bridge-read-buffer "*live-bridge-test*" 2 1000))
                 (res (json-parse-string raw :object-type 'alist)))
            (should (eq (alist-get 'exists res) t))
            (should (= (alist-get 'lineCount res) 3))
            (should (string-match-p "line2" (alist-get 'content res)))
            (should (string-match-p "line3" (alist-get 'content res)))))
      (kill-buffer buf)))
  ;; Allowlist rejects arbitrary paths outside configured Elisp roots
  (should-not (my/live-bridge--allowed-module-p "/tmp/evil.el"))
  (should-not (my/live-bridge--allowed-module-p "/etc/passwd"))
  (should-error (my/live-bridge-reload-module "/tmp/evil.el"))
  (should (my/live-bridge--allowed-module-p
           (expand-file-name "~/Work/dotfiles/config/emacs/.config/emacs/org/lifeos-home.el")))
  ;; Ignorable files are skipped by watcher
  (should (my/lifeos-dev-watch--ignorable-file-p "/tmp/.#lifeos-home.el"))
  (should (my/lifeos-dev-watch--ignorable-file-p "/tmp/lifeos-home-test.el"))
  (should-not (my/lifeos-dev-watch--ignorable-file-p "/tmp/LifeOSHomeApp.ts")))

(ert-deftest my/test-log-friction-and-fix-friction-rpc-bridge ()
  "Verify `udo', `udo-later', `udo-curtain', native-JSON context capture, and `udo.*' RPCs."
  (require 'agents-udo)
  (require 'effect-ui-commands)
  (require 'effect-ui-protocol)
  (should (fboundp 'udo))
  (should (fboundp 'udo-later))
  (should (fboundp 'udo-curtain))
  (should (fboundp 'my/log-friction))
  (should (fboundp 'my/fix-friction))
  (udo-register-handlers)
  (dolist (m '("udo.getContext"
               "udo.launchAgent"
               "udo.openReviewWorkbench"
               "udo.openAgentBuffer"))
    (should (gethash m effect-ui-commands--custom-handlers)))
  (let* ((ctx (udo--capture-live-context "test task"))
         (encoded (effect-ui-protocol-encode ctx)))
    (should (string-match-p "\"initialTask\":\"test task\"" encoded))
    (should (string-match-p "\"bufferName\"" encoded))))

(ert-deftest my/test-udo-permission-allowlist ()
  "Verify `udo--permission-allowed-p' auto-approves safe emacs-live MCP & tests, and blocks destructive ops."
  (require 'agents-udo)
  ;; Allowed
  (should (udo--permission-allowed-p '((:kind . "read") (:title . "File foo.el"))))
  (should (udo--permission-allowed-p '((:kind . "edit") (:title . "File effect-ui-input.el"))))
  (should (udo--permission-allowed-p '((:kind . "execute") (:title . "MCP Tool emacs_status"))))
  (should (udo--permission-allowed-p '((:kind . "execute") (:title . "MCP Tool emacs_reload_module"))))
  (should (udo--permission-allowed-p '((:kind . "execute") (:title . "MCP Tool emacs_remount_lifeos"))))
  (should (udo--permission-allowed-p
           `((:kind . "execute")
             (:title . ,(format "cd %s && EMACS=%s pnpm test:elisp"
                                (expand-file-name "~/Work/effect-ui-emacs")
                                (expand-file-name "~/Work/emacs-nix/result/bin/emacs"))))))
  ;; Blocked (must fall through to user approval)
  (should-not (udo--permission-allowed-p '((:kind . "execute") (:title . "MCP Tool unknown_dangerous_tool"))))
  (should-not (udo--permission-allowed-p '((:kind . "execute") (:title . "rm -rf /tmp/foo"))))
  (should-not (udo--permission-allowed-p '((:kind . "execute") (:title . "cd /tmp && rm -rf foo"))))
  (should-not (udo--permission-allowed-p '((:kind . "execute") (:title . "git push origin main"))))
  (should-not (udo--permission-allowed-p '((:kind . "execute") (:title . "curl https://example.com")))))

(provide 'lifeos-home-and-flow-test)
;;; org/lifeos-home-and-flow-test.el ends here
