;;; agent-workflow-test-docker-tests.el --- Tests for Agent workflow: where its tests run  -*- lexical-binding: t; -*-

;;; Commentary:

;; scripts/test-docker.sh, which `make test' runs: where it runs the tests'
;; command, with stand-ins for uname (a Mac or Linux) and docker (it notes
;; what it's asked, and runs no container).  On Linux, as it is; on a Mac,
;; in a container; on the Mac itself without Docker, or asked to.  Asked for
;; Docker, in a container on both, or not at all.  The image it takes, what
;; the container is given, its exit status, and no container left once it's
;; stopped.

;;; Code:

(require 'agent-workflow-test-helper)

(defconst agent-workflow-test-docker--docker "#!/bin/sh
# Docker, stood in for: each command noted in $NOTES; a container is the
# file $NOTES.container, there from its `run' to its end or its `rm'.
echo \"$*\" >>\"$NOTES\"
case \"$1 $2\" in
  version*) exit \"${NO_DAEMON:-0}\" ;;
  info*) echo \"$INFO\" ;;
  'image ls') printf '%b' \"$TAGS\" ;;
  'image inspect') [ -n \"$BUILT\" ] ;;
  'build '*) cat >/dev/null; exit \"${BUILD:-0}\" ;;
  'ps '*) [ ! -e \"$NOTES.container\" ] || echo 1234 ;;
  'rm '*)
    # STUBBORN: the first rm is stopped before it removes anything.
    if [ -n \"$STUBBORN\" ] && [ ! -e \"$NOTES.stubborn\" ]; then : >\"$NOTES.stubborn\"; exit 1; fi
    rm -f \"$NOTES.container\" ;;
  'run '*)
    : >\"$NOTES.container\"
    echo 'in the container'
    [ -z \"$STAY\" ] || exec sleep 60
    rm -f \"$NOTES.container\"
    exit \"${STATUS:-0}\" ;;
esac
"
  "The stand-in for docker.")

(defun agent-workflow-test-docker--write (file text)
  "Write TEXT in FILE, a program."
  (make-directory (file-name-directory file) t)
  (with-temp-file file (insert text))
  (set-file-modes file #o755))

(defun agent-workflow-test-docker--checkout ()
  "A new checkout, with the stand-ins in its bin/.  Its folder."
  (let ((dir (file-name-as-directory (file-truename (make-temp-file "checkout-" t)))))
    (agent-workflow-test-docker--write (concat dir "bin/uname") "#!/bin/sh\necho \"$SYSTEM\"\n")
    (agent-workflow-test-docker--write (concat dir "bin/docker") agent-workflow-test-docker--docker)
    (agent-workflow-test-docker--write (concat dir "tests.sh") "#!/bin/sh\necho \"here: $*\"\nexit \"${STATUS:-0}\"\n")
    (make-directory (concat dir ".deps/one") t)
    dir))

(defun agent-workflow-test-docker--environment (dir variables)
  "The environment of a run in DIR on a Mac, VARIABLES before it."
  (append variables
          (list "SYSTEM=Darwin" (concat "NOTES=" dir "notes") (concat "PATH=" dir "bin:" (getenv "PATH"))
                (concat "TMPDIR=" dir "tmp")
                "TESTS_ON" "TESTS_IMAGE" "TEST_TIMES" "JOBS" "TEST_STOP_SECONDS")
          process-environment))

(defconst agent-workflow-test-docker--script
  (expand-file-name "scripts/test-docker.sh" agent-workflow-test-root)
  "The script tested.")

(defun agent-workflow-test-docker--run (dir variables &rest arguments)
  "Run the script in the checkout DIR, VARIABLES in its environment.
ARGUMENTS: its command's (default: emacs's, a folder and a test file).
A plist: `:status', `:output', `:docker' (docker's commands, in order)."
  (let ((default-directory dir)
        (notes (concat dir "notes"))
        (process-environment (agent-workflow-test-docker--environment dir variables)))
    (make-directory (concat dir "tmp") t)
    (when (file-exists-p notes) (delete-file notes))
    (with-temp-buffer
      (let ((status (apply #'call-process agent-workflow-test-docker--script nil t nil "./tests.sh"
                           (or arguments '("emacs" "-L" ".deps/one" "--" "tests/a-tests.el")))))
        (list :status status :output (buffer-string)
              :docker (when (file-exists-p notes)
                        (with-temp-buffer
                          (insert-file-contents notes)
                          (buffer-string))))))))

(defun agent-workflow-test-docker--here-p (run)
  "Non-nil if RUN ran the command itself, and no container."
  (and (string-match-p "^here: emacs -L .deps/one -- tests/a-tests.el$" (plist-get run :output))
       (not (string-match-p "^run " (or (plist-get run :docker) "")))))

(ert-deftest agent-workflow-test-docker/on-linux-as-it-is ()
  "On Linux, the command run as it is, its status given: docker not asked,
nothing said."
  (let* ((dir (agent-workflow-test-docker--checkout))
         (run (agent-workflow-test-docker--run dir '("SYSTEM=Linux" "STATUS=3"))))
    (should (eql (plist-get run :status) 3))
    (should (equal (plist-get run :output) "here: emacs -L .deps/one -- tests/a-tests.el\n"))
    (should-not (plist-get run :docker))))

(ert-deftest agent-workflow-test-docker/on-the-mac ()
  "On a Mac, the command run there: asked to, and, saying why, with an Emacs
of one's own, Docker not running or not installed.  TESTS_ON has two values."
  (let ((dir (agent-workflow-test-docker--checkout)))
    (let ((run (agent-workflow-test-docker--run dir '("TESTS_ON=local" "STATUS=1"))))
      (should (agent-workflow-test-docker--here-p run))
      (should (eql (plist-get run :status) 1))
      (should-not (plist-get run :docker)))
    (let ((run (agent-workflow-test-docker--run dir '("TESTS_ON=mars"))))
      (should (eql (plist-get run :status) 2))
      (should (string-search "TESTS_ON=mars: local, docker, or not set" (plist-get run :output))))
    (let ((run (agent-workflow-test-docker--run dir nil "/opt/emacs" "--" "tests/a-tests.el")))
      (should (string-search "EMACS=/opt/emacs: the tests run on the Mac" (plist-get run :output)))
      (should (string-search "here: /opt/emacs" (plist-get run :output))))
    (let ((run (agent-workflow-test-docker--run dir '("NO_DAEMON=1"))))
      (should (string-search "Docker isn't running: the tests run on the Mac" (plist-get run :output)))
      (should (agent-workflow-test-docker--here-p run)))
    ;; A PATH with no docker on it, wherever this machine has its own.
    (delete-file (concat dir "bin/docker"))
    (make-symbolic-link (executable-find "bash") (concat dir "bin/bash"))
    (let ((run (agent-workflow-test-docker--run dir (list (concat "PATH=" dir "bin")))))
      (should (string-search "Docker isn't installed: the tests run on the Mac" (plist-get run :output)))
      (should (agent-workflow-test-docker--here-p run)))))

(ert-deftest agent-workflow-test-docker/in-a-container ()
  "On a Mac with Docker, the command in a container, its status given; one
failing isn't run again on the Mac.  The container has the checkout, its
dependencies, the folders of the load-path outside it, JOBS and the times."
  (let* ((dir (agent-workflow-test-docker--checkout))
         (other (file-truename (make-temp-file "other-" t)))
         (times (file-truename (make-temp-file "times-" t))))
    (dolist (status '(0 1))
      (let ((run (agent-workflow-test-docker--run dir (list (format "STATUS=%d" status) "TAGS=0123456789ab\n"))))
        (should (eql (plist-get run :status) status))
        (should (string-search "in the container" (plist-get run :output)))
        (should-not (string-search "here:" (plist-get run :output)))))
    (let ((docker (plist-get (agent-workflow-test-docker--run
                              dir (list "TAGS=0123456789ab\n" "JOBS=3" (concat "TEST_TIMES=" times "/mine"))
                              "emacs" "-L" "." "-L" ".deps/one" "-L" other "--" "tests/a-tests.el")
                             :docker))
          (root (directory-file-name dir)))
      (dolist (argument (list (format "-v %s:/tests/checkout:ro" root)
                              (format "-v %s/.deps/one:%s/.deps/one:ro" root root)
                              (format "-v %s:%s:ro" other other)
                              (format "-v %s:/tests/times -e TEST_TIMES=/tests/times/mine" times)
                              "-e JOBS=3"
                              (format "tests ./tests.sh emacs -L . -L .deps/one -L %s -- tests/a-tests.el" other)))
        (ert-info (argument) (should (string-search argument docker)))))
    (should-not (directory-files (concat dir "tmp") nil directory-files-no-dot-files-regexp))))

(ert-deftest agent-workflow-test-docker/docker-asked-for ()
  "TESTS_ON=docker: in a container on a Mac and on Linux, its status given.
Docker not running or not installed, or an Emacs of one's own: refused,
saying why, the command not run."
  (let ((dir (agent-workflow-test-docker--checkout)))
    (dolist (system '("Darwin" "Linux"))
      (ert-info (system)
        (let ((asked (list "TESTS_ON=docker" (concat "SYSTEM=" system) "TAGS=0123456789ab\n")))
          (cl-flet ((refused (run status why)
                      (should (eql (plist-get run :status) status))
                      (should (string-search why (plist-get run :output)))
                      (should-not (string-search "here:" (plist-get run :output)))
                      (should-not (string-match-p "^run " (or (plist-get run :docker) "")))))
            (let ((run (agent-workflow-test-docker--run dir (cons "STATUS=3" asked))))
              (should (eql (plist-get run :status) 3))
              (should (string-search "test-docker.sh: in Docker (doom-config-tests:0123456789ab)\n"
                                     (plist-get run :output)))
              (should (string-search "in the container" (plist-get run :output)))
              (should-not (string-search "here:" (plist-get run :output))))
            (refused (agent-workflow-test-docker--run dir (cons "NO_DAEMON=1" asked))
                     1 "Docker isn't running, and TESTS_ON=docker asks for it: no test is run")
            (refused (agent-workflow-test-docker--run dir asked "/opt/emacs" "--" "tests/a-tests.el")
                     2 "TESTS_ON=docker with EMACS=/opt/emacs")))))
    (delete-file (concat dir "bin/docker"))
    (make-symbolic-link (executable-find "bash") (concat dir "bin/bash"))
    (let ((run (agent-workflow-test-docker--run
                dir (list "TESTS_ON=docker" "SYSTEM=Linux" (concat "PATH=" dir "bin")))))
      (should (eql (plist-get run :status) 1))
      (should (string-search "Docker isn't installed, and TESTS_ON=docker asks for it" (plist-get run :output)))
      (should-not (string-search "here:" (plist-get run :output))))))

(ert-deftest agent-workflow-test-docker/as-you-on-linux ()
  "On Linux, the command runs as the user whose folders it's given; as root
on a Mac, for root, and in a Docker that is the user's own.  A dependency in
a hidden folder, as a remote machine is sent them, is mounted too."
  (let* ((dir (agent-workflow-test-docker--checkout))
         (root (directory-file-name dir))
         (you " --user 1234:567 "))
    (agent-workflow-test-docker--write
     (concat dir "bin/id") "#!/bin/sh\ncase $1 in -u) echo \"${ID:-1234}\" ;; *) echo 567 ;; esac\n")
    (make-directory (concat dir ".deps/.check/one") t)
    (cl-flet ((docker (&rest variables)
                (plist-get (agent-workflow-test-docker--run
                            dir (append variables '("TESTS_ON=docker" "TAGS=0123456789ab\n")))
                           :docker)))
      (let ((docker (docker "SYSTEM=Linux" "INFO=Debian [name=seccomp]")))
        (should (string-search you docker))
        (should (string-search (format "--tmpfs %s:rw,exec,size=2048m,uid=1234,gid=567 " root) docker))
        (should (string-search (format "-v %s/.deps/.check:%s/.deps/.check:ro" root root) docker)))
      (dolist (variables '(("SYSTEM=Linux" "INFO=Debian [name=seccomp name=rootless]")
                           ("SYSTEM=Linux" "INFO=Docker Desktop []")
                           ("SYSTEM=Linux" "ID=0")
                           ("SYSTEM=Darwin")))
        (ert-info ((format "%s" variables))
          (should-not (string-search "--user" (apply #'docker variables))))))))

(ert-deftest agent-workflow-test-docker/its-image ()
  "TESTS_IMAGE; else the newest doom-config-tests with a hash for a tag; else
its own, built when it isn't there.  One that doesn't build ends the run."
  (let ((dir (agent-workflow-test-docker--checkout)))
    (cl-flet ((image (variables)
                (let ((docker (plist-get (agent-workflow-test-docker--run dir variables) :docker)))
                  (should (string-match " \\([a-z-]+:[a-z0-9]+\\) bash -c" docker))
                  (cons (match-string 1 docker) (and (string-match-p "^build " docker) t)))))
      (should (equal (image '("TESTS_IMAGE=mine:1" "TAGS=0123456789ab\n")) '("mine:1")))
      (should (equal (image '("TAGS=latest\nba9876543210\n0123456789ab\n")) '("doom-config-tests:ba9876543210")))
      (pcase-let ((`(,name . ,built) (image '("TAGS=latest\n"))))
        (should (string-match-p "\\`agent-emacs-tests:[0-9a-f]\\{12\\}\\'" name))
        (should built)
        (should (equal (image '("BUILT=1")) (list name)))))
    (let ((run (agent-workflow-test-docker--run dir '("BUILD=1"))))
      (should (eql (plist-get run :status) 1))
      (should (string-search "the image didn't build" (plist-get run :output)))
      (should-not (string-search "here:" (plist-get run :output)))
      (should-not (string-match-p "^run " (plist-get run :docker))))))

(ert-deftest agent-workflow-test-docker/stopped-no-container-left ()
  "Stopped (TERM), it removes its container and exits with 130; killed, its
container is removed all the same.  So is it when the first docker that
removes it is stopped too, as a remote machine's job is."
  (dolist (signal '(TERM KILL))
    (ert-info ((symbol-name signal))
      (let* ((dir (agent-workflow-test-docker--checkout))
             (container (concat dir "notes.container"))
             (wait (lambda (predicate)
                     (let ((end (time-add nil 20)))
                       (while (and (not (funcall predicate)) (time-less-p nil end))
                         (accept-process-output nil 0.05))
                       (funcall predicate)))))
        (make-directory (concat dir "tmp"))
        (let* ((default-directory dir)
               (process-environment (agent-workflow-test-docker--environment
                                     dir '("STAY=1" "STUBBORN=1" "TAGS=0123456789ab\n")))
               (run (make-process :name "test-docker" :noquery t
                                  :command (list agent-workflow-test-docker--script "./tests.sh" "emacs" "--" "a-tests.el"))))
          (should (funcall wait (lambda () (file-exists-p container))))
          (signal-process run signal)
          (should (funcall wait (lambda () (not (process-live-p run)))))
          (when (eq signal 'TERM) (should (eql (process-exit-status run) 130)))
          (should (funcall wait (lambda () (not (file-exists-p container)))))
          (should (funcall wait (lambda () (not (directory-files (concat dir "tmp") nil
                                                                 directory-files-no-dot-files-regexp))))))))))

(provide 'agent-workflow-test-docker-tests)
;;; agent-workflow-test-docker-tests.el ends here
