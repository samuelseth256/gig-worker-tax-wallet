;; Gig Worker Tax Deduction Wallet
;; Auto-withhold and remit taxes for freelance earnings

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-registered (err u101))
(define-constant err-already-registered (err u102))
(define-constant err-invalid-rate (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-transfer-failed (err u106))
(define-constant err-not-authorized (err u107))
(define-constant err-invalid-address (err u108))
(define-constant err-tax-authority-exists (err u109))
(define-constant err-tax-authority-not-found (err u110))
(define-constant err-payment-not-found (err u111))
(define-constant err-already-withdrawn (err u112))

;; Maximum withholding rate (50% represented as 5000 basis points)
(define-constant max-withholding-rate u5000)

;; Basis points for percentage calculations (100% = 10000)
(define-constant basis-points u10000)

;; Data Variables
(define-data-var total-workers uint u0)
(define-data-var total-payments-processed uint u0)
(define-data-var total-taxes-withheld uint u0)
(define-data-var total-taxes-remitted uint u0)

;; Worker Profile Structure
(define-map workers
  principal
  {
    registered: bool,
    withholding-rate: uint,
    net-balance: uint,
    tax-balance: uint,
    total-earned: uint,
    total-withdrawn: uint,
    payment-count: uint,
    registration-block: uint
  }
)

;; Payment Records
(define-map payment-records
  { worker: principal, payment-id: uint }
  {
    gross-amount: uint,
    tax-withheld: uint,
    net-amount: uint,
    payer: principal,
    timestamp: uint,
    block-height: uint
  }
)

;; Tax Authority Registry
(define-map tax-authorities
  principal
  {
    authorized: bool,
    name: (string-ascii 50),
    total-received: uint,
    added-at: uint
  }
)

;; Tax Remittance Records
(define-map remittance-records
  { worker: principal, remittance-id: uint }
  {
    amount: uint,
    tax-authority: principal,
    timestamp: uint,
    block-height: uint,
    tax-period: (string-ascii 20)
  }
)

;; Worker payment counter
(define-map worker-payment-counter principal uint)

;; Worker remittance counter
(define-map worker-remittance-counter principal uint)

;; Read-only functions

(define-read-only (get-worker-profile (worker principal))
  (map-get? workers worker)
)

(define-read-only (get-worker-net-balance (worker principal))
  (default-to u0 (get net-balance (map-get? workers worker)))
)

(define-read-only (get-worker-tax-balance (worker principal))
  (default-to u0 (get tax-balance (map-get? workers worker)))
)

(define-read-only (get-worker-withholding-rate (worker principal))
  (default-to u0 (get withholding-rate (map-get? workers worker)))
)

(define-read-only (is-worker-registered (worker principal))
  (default-to false (get registered (map-get? workers worker)))
)

(define-read-only (get-payment-record (worker principal) (payment-id uint))
  (map-get? payment-records { worker: worker, payment-id: payment-id })
)

(define-read-only (get-tax-authority (authority principal))
  (map-get? tax-authorities authority)
)

(define-read-only (is-tax-authority-authorized (authority principal))
  (default-to false (get authorized (map-get? tax-authorities authority)))
)

(define-read-only (get-remittance-record (worker principal) (remittance-id uint))
  (map-get? remittance-records { worker: worker, remittance-id: remittance-id })
)

(define-read-only (get-total-workers)
  (var-get total-workers)
)

(define-read-only (get-total-payments-processed)
  (var-get total-payments-processed)
)

(define-read-only (get-total-taxes-withheld)
  (var-get total-taxes-withheld)
)

(define-read-only (get-total-taxes-remitted)
  (var-get total-taxes-remitted)
)

(define-read-only (get-worker-payment-count (worker principal))
  (default-to u0 (map-get? worker-payment-counter worker))
)

(define-read-only (get-worker-remittance-count (worker principal))
  (default-to u0 (map-get? worker-remittance-counter worker))
)

(define-read-only (calculate-tax-withholding (gross-amount uint) (withholding-rate uint))
  (ok {
    tax-amount: (/ (* gross-amount withholding-rate) basis-points),
    net-amount: (- gross-amount (/ (* gross-amount withholding-rate) basis-points))
  })
)

;; Private functions

(define-private (is-valid-withholding-rate (rate uint))
  (and (> rate u0) (<= rate max-withholding-rate))
)

;; Public functions

;; Register as a gig worker
(define-public (register-worker (withholding-rate uint))
  (let
    (
      (worker tx-sender)
      (existing-profile (map-get? workers worker))
    )
    (asserts! (is-none existing-profile) err-already-registered)
    (asserts! (is-valid-withholding-rate withholding-rate) err-invalid-rate)
    (map-set workers worker {
      registered: true,
      withholding-rate: withholding-rate,
      net-balance: u0,
      tax-balance: u0,
      total-earned: u0,
      total-withdrawn: u0,
      payment-count: u0,
      registration-block: stacks-block-height
    })
    (map-set worker-payment-counter worker u0)
    (map-set worker-remittance-counter worker u0)
    (var-set total-workers (+ (var-get total-workers) u1))
    (ok true)
  )
)

;; Update withholding rate
(define-public (update-withholding-rate (new-rate uint))
  (let
    (
      (worker tx-sender)
      (worker-profile (unwrap! (map-get? workers worker) err-not-registered))
    )
    (asserts! (is-valid-withholding-rate new-rate) err-invalid-rate)
    (map-set workers worker (merge worker-profile { withholding-rate: new-rate }))
    (ok true)
  )
)

;; Receive payment with automatic tax withholding
(define-public (receive-payment (worker principal) (gross-amount uint))
  (let
    (
      (payer tx-sender)
      (worker-profile (unwrap! (map-get? workers worker) err-not-registered))
      (withholding-rate (get withholding-rate worker-profile))
      (tax-amount (/ (* gross-amount withholding-rate) basis-points))
      (net-amount (- gross-amount tax-amount))
      (payment-id (+ (get payment-count worker-profile) u1))
      (current-net-balance (get net-balance worker-profile))
      (current-tax-balance (get tax-balance worker-profile))
      (current-total-earned (get total-earned worker-profile))
    )
    (asserts! (> gross-amount u0) err-invalid-amount)
    (asserts! (> net-amount u0) err-invalid-amount)
    
    ;; Transfer payment from payer
    (try! (stx-transfer? gross-amount payer (as-contract tx-sender)))
    
    ;; Update worker profile
    (map-set workers worker (merge worker-profile {
      net-balance: (+ current-net-balance net-amount),
      tax-balance: (+ current-tax-balance tax-amount),
      total-earned: (+ current-total-earned gross-amount),
      payment-count: payment-id
    }))
    
    ;; Record payment details
    (map-set payment-records { worker: worker, payment-id: payment-id } {
      gross-amount: gross-amount,
      tax-withheld: tax-amount,
      net-amount: net-amount,
      payer: payer,
      timestamp: stacks-block-height,
      block-height: stacks-block-height
    })
    
    ;; Update global counters
    (var-set total-payments-processed (+ (var-get total-payments-processed) u1))
    (var-set total-taxes-withheld (+ (var-get total-taxes-withheld) tax-amount))
    
    (ok { payment-id: payment-id, tax-withheld: tax-amount, net-amount: net-amount })
  )
)

;; Withdraw net earnings
(define-public (withdraw-net-earnings (amount uint))
  (let
    (
      (worker tx-sender)
      (worker-profile (unwrap! (map-get? workers worker) err-not-registered))
      (current-net-balance (get net-balance worker-profile))
      (current-total-withdrawn (get total-withdrawn worker-profile))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= current-net-balance amount) err-insufficient-balance)
    
    ;; Transfer net earnings to worker
    (try! (as-contract (stx-transfer? amount tx-sender worker)))
    
    ;; Update worker profile
    (map-set workers worker (merge worker-profile {
      net-balance: (- current-net-balance amount),
      total-withdrawn: (+ current-total-withdrawn amount)
    }))
    
    (ok amount)
  )
)

;; Add tax authority
(define-public (add-tax-authority (authority principal) (name (string-ascii 50)))
  (let
    (
      (existing-authority (map-get? tax-authorities authority))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none existing-authority) err-tax-authority-exists)
    (map-set tax-authorities authority {
      authorized: true,
      name: name,
      total-received: u0,
      added-at: stacks-block-height
    })
    (ok true)
  )
)

;; Remove tax authority
(define-public (remove-tax-authority (authority principal))
  (let
    (
      (authority-record (unwrap! (map-get? tax-authorities authority) err-tax-authority-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set tax-authorities authority (merge authority-record { authorized: false }))
    (ok true)
  )
)

;; Remit withheld taxes to authority
(define-public (remit-taxes (amount uint) (tax-authority principal) (tax-period (string-ascii 20)))
  (let
    (
      (worker tx-sender)
      (worker-profile (unwrap! (map-get? workers worker) err-not-registered))
      (authority-record (unwrap! (map-get? tax-authorities tax-authority) err-tax-authority-not-found))
      (current-tax-balance (get tax-balance worker-profile))
      (remittance-id (+ (default-to u0 (map-get? worker-remittance-counter worker)) u1))
      (authority-total (get total-received authority-record))
    )
    (asserts! (get authorized authority-record) err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= current-tax-balance amount) err-insufficient-balance)
    
    ;; Transfer taxes to authority
    (try! (as-contract (stx-transfer? amount tx-sender tax-authority)))
    
    ;; Update worker profile
    (map-set workers worker (merge worker-profile {
      tax-balance: (- current-tax-balance amount)
    }))
    
    ;; Update authority record
    (map-set tax-authorities tax-authority (merge authority-record {
      total-received: (+ authority-total amount)
    }))
    
    ;; Record remittance
    (map-set remittance-records { worker: worker, remittance-id: remittance-id } {
      amount: amount,
      tax-authority: tax-authority,
      timestamp: stacks-block-height,
      block-height: stacks-block-height,
      tax-period: tax-period
    })
    
    (map-set worker-remittance-counter worker remittance-id)
    
    ;; Update global counter
    (var-set total-taxes-remitted (+ (var-get total-taxes-remitted) amount))
    
    (ok remittance-id)
  )
)

;; Get complete worker summary
(define-read-only (get-worker-summary (worker principal))
  (let
    (
      (profile (unwrap! (map-get? workers worker) err-not-registered))
    )
    (ok {
      registered: (get registered profile),
      withholding-rate: (get withholding-rate profile),
      net-balance: (get net-balance profile),
      tax-balance: (get tax-balance profile),
      total-earned: (get total-earned profile),
      total-withdrawn: (get total-withdrawn profile),
      payment-count: (get payment-count profile),
      registration-block: (get registration-block profile),
      remittance-count: (default-to u0 (map-get? worker-remittance-counter worker))
    })
  )
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  (ok {
    total-workers: (var-get total-workers),
    total-payments-processed: (var-get total-payments-processed),
    total-taxes-withheld: (var-get total-taxes-withheld),
    total-taxes-remitted: (var-get total-taxes-remitted),
    taxes-pending: (- (var-get total-taxes-withheld) (var-get total-taxes-remitted))
  })
)

;; title: gig-tax-wallet
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

