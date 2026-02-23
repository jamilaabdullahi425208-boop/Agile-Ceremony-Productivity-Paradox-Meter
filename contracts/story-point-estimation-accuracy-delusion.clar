;; title: story-point-estimation-accuracy-delusion
;; version: 1.0.0
;; summary: Tracks story point estimates versus actual completion times to measure estimation accuracy
;; description: This contract records task estimates, actual completion times, and calculates
;; the "delusion score" - the ratio between estimated and actual effort. It helps teams
;; identify patterns of chronic underestimation and improve their planning accuracy.

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-estimate (err u103))
(define-constant err-invalid-completion (err u104))
(define-constant err-not-completed (err u105))
(define-constant err-unauthorized (err u106))

;; data vars
;;
(define-data-var task-counter uint u0)
(define-data-var total-tasks uint u0)
(define-data-var total-completed-tasks uint u0)

;; data maps
;;
;; Map to store task estimation data
(define-map tasks
  { task-id: uint }
  {
    creator: principal,
    description: (string-ascii 256),
    estimated-points: uint,
    actual-days: (optional uint),
    created-at: uint,
    completed-at: (optional uint),
    delusion-score: (optional uint),
    is-completed: bool
  }
)

;; Map to store team/user statistics
(define-map user-stats
  { user: principal }
  {
    total-estimates: uint,
    total-completed: uint,
    total-delusion-score: uint,
    average-delusion: uint
  }
)

;; Map to track historical estimates by user
(define-map user-task-list
  { user: principal, index: uint }
  { task-id: uint }
)

;; public functions
;;

;; Record a new task estimate
(define-public (record-estimate (description (string-ascii 256)) (estimated-points uint))
  (let
    (
      (new-task-id (+ (var-get task-counter) u1))
    )
    ;; Validate inputs
    (asserts! (> estimated-points u0) err-invalid-estimate)
    (asserts! (> (len description) u0) err-invalid-estimate)
    
    ;; Create the task record
    (map-set tasks
      { task-id: new-task-id }
      {
        creator: tx-sender,
        description: description,
        estimated-points: estimated-points,
        actual-days: none,
        created-at: burn-block-height,
        completed-at: none,
        delusion-score: none,
        is-completed: false
      }
    )
    
    ;; Update counters
    (var-set task-counter new-task-id)
    (var-set total-tasks (+ (var-get total-tasks) u1))
    
    ;; Update user stats
    (update-user-estimate-count tx-sender)
    
    ;; Add to user task list
    (add-to-user-task-list tx-sender new-task-id)
    
    (ok new-task-id)
  )
)

;; Record actual completion time for a task
(define-public (record-completion (task-id uint) (actual-days uint))
  (let
    (
      (task (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
    )
    ;; Validate that task exists and is not already completed
    (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
    (asserts! (not (get is-completed task)) err-already-exists)
    (asserts! (> actual-days u0) err-invalid-completion)
    
    ;; Calculate delusion score (actual-days * 100 / estimated-points)
    ;; Multiply by 100 to maintain precision without decimals
    (let
      (
        (estimated (get estimated-points task))
        (delusion (/ (* actual-days u100) estimated))
      )
      ;; Update task with completion data
      (map-set tasks
        { task-id: task-id }
        (merge task {
          actual-days: (some actual-days),
          completed-at: (some burn-block-height),
          delusion-score: (some delusion),
          is-completed: true
        })
      )
      
      ;; Update global counter
      (var-set total-completed-tasks (+ (var-get total-completed-tasks) u1))
      
      ;; Update user statistics
      (update-user-completion-stats tx-sender delusion)
      
      (ok delusion)
    )
  )
)

;; Update task description (only creator can update)
(define-public (update-task-description (task-id uint) (new-description (string-ascii 256)))
  (let
    (
      (task (unwrap! (map-get? tasks { task-id: task-id }) err-not-found))
    )
    (asserts! (is-eq (get creator task) tx-sender) err-unauthorized)
    (asserts! (> (len new-description) u0) err-invalid-estimate)
    
    (map-set tasks
      { task-id: task-id }
      (merge task { description: new-description })
    )
    (ok true)
  )
)

;; read only functions
;;

;; Get task details
(define-read-only (get-task (task-id uint))
  (map-get? tasks { task-id: task-id })
)

;; Get delusion score for a specific task
(define-read-only (get-delusion-score (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task (ok (get delusion-score task))
    err-not-found
  )
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

;; Get total number of tasks
(define-read-only (get-total-tasks)
  (ok (var-get total-tasks))
)

;; Get total completed tasks
(define-read-only (get-total-completed-tasks)
  (ok (var-get total-completed-tasks))
)

;; Calculate overall completion rate (as percentage * 100)
(define-read-only (get-completion-rate)
  (let
    (
      (total (var-get total-tasks))
      (completed (var-get total-completed-tasks))
    )
    (if (is-eq total u0)
      (ok u0)
      (ok (/ (* completed u10000) total))
    )
  )
)

;; Get user's task by index
(define-read-only (get-user-task (user principal) (index uint))
  (map-get? user-task-list { user: user, index: index })
)

;; private functions
;;

;; Update user estimate count
(define-private (update-user-estimate-count (user principal))
  (match (map-get? user-stats { user: user })
    stats
      (map-set user-stats
        { user: user }
        (merge stats {
          total-estimates: (+ (get total-estimates stats) u1)
        })
      )
    ;; Create new stats entry
    (map-set user-stats
      { user: user }
      {
        total-estimates: u1,
        total-completed: u0,
        total-delusion-score: u0,
        average-delusion: u0
      }
    )
  )
)

;; Update user completion statistics
(define-private (update-user-completion-stats (user principal) (delusion-score uint))
  (match (map-get? user-stats { user: user })
    stats
      (let
        (
          (new-completed (+ (get total-completed stats) u1))
          (new-total-delusion (+ (get total-delusion-score stats) delusion-score))
          (new-average (/ new-total-delusion new-completed))
        )
        (map-set user-stats
          { user: user }
          (merge stats {
            total-completed: new-completed,
            total-delusion-score: new-total-delusion,
            average-delusion: new-average
          })
        )
      )
    ;; Should not happen if record-estimate was called first
    (map-set user-stats
      { user: user }
      {
        total-estimates: u0,
        total-completed: u1,
        total-delusion-score: delusion-score,
        average-delusion: delusion-score
      }
    )
  )
)

;; Add task to user's task list
(define-private (add-to-user-task-list (user principal) (task-id uint))
  (match (map-get? user-stats { user: user })
    stats
      (let
        (
          (index (get total-estimates stats))
        )
        (map-set user-task-list
          { user: user, index: index }
          { task-id: task-id }
        )
      )
    ;; First task for user
    (map-set user-task-list
      { user: user, index: u0 }
      { task-id: task-id }
    )
  )
)

