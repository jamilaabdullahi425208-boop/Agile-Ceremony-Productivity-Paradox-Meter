;; title: retrospective-action-item-completion-rate
;; version: 1.0.0
;; summary: Tracks retrospective action items and their completion rates
;; description: This contract manages action items created during agile retrospectives,
;; tracking their status, completion rates, and helping teams measure follow-through
;; on improvement commitments. It exposes patterns of recurring incomplete items.

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-status (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-invalid-input (err u205))

;; Status constants
(define-constant status-pending "pending")
(define-constant status-in-progress "in-progress")
(define-constant status-completed "completed")
(define-constant status-abandoned "abandoned")

;; data vars
;;
(define-data-var action-item-counter uint u0)
(define-data-var retrospective-counter uint u0)
(define-data-var total-action-items uint u0)
(define-data-var total-completed-items uint u0)
(define-data-var total-abandoned-items uint u0)

;; data maps
;;
;; Map to store retrospective metadata
(define-map retrospectives
  { retro-id: uint }
  {
    creator: principal,
    title: (string-ascii 256),
    created-at: uint,
    total-items: uint,
    completed-items: uint,
    abandoned-items: uint
  }
)

;; Map to store action items
(define-map action-items
  { item-id: uint }
  {
    retro-id: uint,
    creator: principal,
    description: (string-ascii 512),
    status: (string-ascii 20),
    created-at: uint,
    updated-at: uint,
    completed-at: (optional uint),
    assignee: (optional principal)
  }
)

;; Map to track action items by retrospective
(define-map retro-items
  { retro-id: uint, index: uint }
  { item-id: uint }
)

;; Map to track user's action items
(define-map user-action-items
  { user: principal, index: uint }
  { item-id: uint }
)

;; Map to store user statistics
(define-map user-stats
  { user: principal }
  {
    total-created: uint,
    total-assigned: uint,
    total-completed: uint,
    total-abandoned: uint,
    completion-rate: uint
  }
)

;; public functions
;;

;; Create a new retrospective
(define-public (create-retrospective (title (string-ascii 256)))
  (let
    (
      (new-retro-id (+ (var-get retrospective-counter) u1))
    )
    (asserts! (> (len title) u0) err-invalid-input)
    
    (map-set retrospectives
      { retro-id: new-retro-id }
      {
        creator: tx-sender,
        title: title,
        created-at: burn-block-height,
        total-items: u0,
        completed-items: u0,
        abandoned-items: u0
      }
    )
    
    (var-set retrospective-counter new-retro-id)
    (ok new-retro-id)
  )
)

;; Create a new action item
(define-public (create-action-item (retro-id uint) (description (string-ascii 512)) (assignee (optional principal)))
  (let
    (
      (new-item-id (+ (var-get action-item-counter) u1))
      (retro (unwrap! (map-get? retrospectives { retro-id: retro-id }) err-not-found))
    )
    (asserts! (> (len description) u0) err-invalid-input)
    
    ;; Create action item
    (map-set action-items
      { item-id: new-item-id }
      {
        retro-id: retro-id,
        creator: tx-sender,
        description: description,
        status: status-pending,
        created-at: burn-block-height,
        updated-at: burn-block-height,
        completed-at: none,
        assignee: assignee
      }
    )
    
    ;; Update counters
    (var-set action-item-counter new-item-id)
    (var-set total-action-items (+ (var-get total-action-items) u1))
    
    ;; Update retrospective item count
    (update-retro-item-count retro-id)
    
    ;; Add to retro items list
    (add-to-retro-items-list retro-id new-item-id)
    
    ;; Update user stats
    (update-user-created-count tx-sender)
    
    ;; If assigned, update assignee stats
    (match assignee
      assigned-user (update-user-assigned-count assigned-user)
      true
    )
    
    (ok new-item-id)
  )
)

;; Update action item status
(define-public (update-status (item-id uint) (new-status (string-ascii 20)))
  (let
    (
      (item (unwrap! (map-get? action-items { item-id: item-id }) err-not-found))
    )
    ;; Validate status
    (asserts! (or
      (is-eq new-status status-pending)
      (is-eq new-status status-in-progress)
      (is-eq new-status status-completed)
      (is-eq new-status status-abandoned)
    ) err-invalid-status)
    
    ;; Check authorization
    (asserts! (or
      (is-eq (get creator item) tx-sender)
      (match (get assignee item)
        assigned (is-eq assigned tx-sender)
        false
      )
    ) err-unauthorized)
    
    ;; Update item
    (if (is-eq new-status status-completed)
      (begin
        (map-set action-items
          { item-id: item-id }
          (merge item {
            status: new-status,
            updated-at: burn-block-height,
            completed-at: (some burn-block-height)
          })
        )
        (var-set total-completed-items (+ (var-get total-completed-items) u1))
        (update-retro-completed-count (get retro-id item))
        (match (get assignee item)
          assigned (update-user-completed-count assigned)
          true
        )
      )
      (if (is-eq new-status status-abandoned)
        (begin
          (map-set action-items
            { item-id: item-id }
            (merge item {
              status: new-status,
              updated-at: burn-block-height
            })
          )
          (var-set total-abandoned-items (+ (var-get total-abandoned-items) u1))
          (update-retro-abandoned-count (get retro-id item))
          (match (get assignee item)
            assigned (update-user-abandoned-count assigned)
            true
          )
        )
        (map-set action-items
          { item-id: item-id }
          (merge item {
            status: new-status,
            updated-at: burn-block-height
          })
        )
      )
    )
    (ok true)
  )
)

;; Assign action item to user
(define-public (assign-item (item-id uint) (assignee principal))
  (let
    (
      (item (unwrap! (map-get? action-items { item-id: item-id }) err-not-found))
    )
    (asserts! (is-eq (get creator item) tx-sender) err-unauthorized)
    
    (map-set action-items
      { item-id: item-id }
      (merge item {
        assignee: (some assignee),
        updated-at: burn-block-height
      })
    )
    
    (update-user-assigned-count assignee)
    (ok true)
  )
)

;; read only functions
;;

;; Get action item details
(define-read-only (get-action-item (item-id uint))
  (map-get? action-items { item-id: item-id })
)

;; Get retrospective details
(define-read-only (get-retrospective (retro-id uint))
  (map-get? retrospectives { retro-id: retro-id })
)

;; Get completion rate for a retrospective (percentage * 100)
(define-read-only (get-completion-rate (retro-id uint))
  (match (map-get? retrospectives { retro-id: retro-id })
    retro
      (let
        (
          (total (get total-items retro))
          (completed (get completed-items retro))
        )
        (if (is-eq total u0)
          (ok u0)
          (ok (/ (* completed u10000) total))
        )
      )
    err-not-found
  )
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

;; Get total action items
(define-read-only (get-total-action-items)
  (ok (var-get total-action-items))
)

;; Get total completed items
(define-read-only (get-total-completed-items)
  (ok (var-get total-completed-items))
)

;; Get overall completion rate (percentage * 100)
(define-read-only (get-overall-completion-rate)
  (let
    (
      (total (var-get total-action-items))
      (completed (var-get total-completed-items))
    )
    (if (is-eq total u0)
      (ok u0)
      (ok (/ (* completed u10000) total))
    )
  )
)

;; Get retro item by index
(define-read-only (get-retro-item (retro-id uint) (index uint))
  (map-get? retro-items { retro-id: retro-id, index: index })
)

;; private functions
;;

;; Update retrospective item count
(define-private (update-retro-item-count (retro-id uint))
  (match (map-get? retrospectives { retro-id: retro-id })
    retro
      (map-set retrospectives
        { retro-id: retro-id }
        (merge retro {
          total-items: (+ (get total-items retro) u1)
        })
      )
    false
  )
)

;; Update retrospective completed count
(define-private (update-retro-completed-count (retro-id uint))
  (match (map-get? retrospectives { retro-id: retro-id })
    retro
      (map-set retrospectives
        { retro-id: retro-id }
        (merge retro {
          completed-items: (+ (get completed-items retro) u1)
        })
      )
    false
  )
)

;; Update retrospective abandoned count
(define-private (update-retro-abandoned-count (retro-id uint))
  (match (map-get? retrospectives { retro-id: retro-id })
    retro
      (map-set retrospectives
        { retro-id: retro-id }
        (merge retro {
          abandoned-items: (+ (get abandoned-items retro) u1)
        })
      )
    false
  )
)

;; Add item to retro items list
(define-private (add-to-retro-items-list (retro-id uint) (item-id uint))
  (match (map-get? retrospectives { retro-id: retro-id })
    retro
      (let
        (
          (index (- (get total-items retro) u1))
        )
        (map-set retro-items
          { retro-id: retro-id, index: index }
          { item-id: item-id }
        )
      )
    false
  )
)

;; Update user created count
(define-private (update-user-created-count (user principal))
  (match (map-get? user-stats { user: user })
    stats
      (map-set user-stats
        { user: user }
        (merge stats {
          total-created: (+ (get total-created stats) u1)
        })
      )
    (map-set user-stats
      { user: user }
      {
        total-created: u1,
        total-assigned: u0,
        total-completed: u0,
        total-abandoned: u0,
        completion-rate: u0
      }
    )
  )
)

;; Update user assigned count
(define-private (update-user-assigned-count (user principal))
  (match (map-get? user-stats { user: user })
    stats
      (map-set user-stats
        { user: user }
        (merge stats {
          total-assigned: (+ (get total-assigned stats) u1)
        })
      )
    (map-set user-stats
      { user: user }
      {
        total-created: u0,
        total-assigned: u1,
        total-completed: u0,
        total-abandoned: u0,
        completion-rate: u0
      }
    )
  )
)

;; Update user completed count
(define-private (update-user-completed-count (user principal))
  (match (map-get? user-stats { user: user })
    stats
      (let
        (
          (new-completed (+ (get total-completed stats) u1))
          (assigned (get total-assigned stats))
          (new-rate (if (> assigned u0) (/ (* new-completed u10000) assigned) u0))
        )
        (map-set user-stats
          { user: user }
          (merge stats {
            total-completed: new-completed,
            completion-rate: new-rate
          })
        )
      )
    false
  )
)

;; Update user abandoned count
(define-private (update-user-abandoned-count (user principal))
  (match (map-get? user-stats { user: user })
    stats
      (map-set user-stats
        { user: user }
        (merge stats {
          total-abandoned: (+ (get total-abandoned stats) u1)
        })
      )
    false
  )
)

