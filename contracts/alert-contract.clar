;; Alert Contract
;; Smart contract to log, verify, and broadcast AI-generated fraud alerts
;; Implements a reputation-based system to ensure alert quality and prevent false positives

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u200))
(define-constant ERR-NOT-FOUND (err u201))
(define-constant ERR-INVALID-INPUT (err u202))
(define-constant ERR-INSUFFICIENT-BALANCE (err u203))
(define-constant ERR-UNAUTHORIZED (err u204))
(define-constant ERR-ALREADY-VERIFIED (err u205))
(define-constant ERR-ALERT-EXPIRED (err u206))
(define-constant ERR-INSUFFICIENT-STAKE (err u207))
(define-constant ERR-NOT-SUBSCRIBED (err u208))

;; Alert severity levels
(define-constant SEVERITY-LOW u1)
(define-constant SEVERITY-MEDIUM u2)
(define-constant SEVERITY-HIGH u3)
(define-constant SEVERITY-CRITICAL u4)

;; Alert statuses
(define-constant STATUS-PENDING u1)
(define-constant STATUS-VERIFIED u2)
(define-constant STATUS-REJECTED u3)
(define-constant STATUS-EXPIRED u4)

;; Data Variables
(define-data-var next-alert-id uint u1)
(define-data-var alert-expiry-blocks uint u144) ;; ~24 hours in blocks
(define-data-var minimum-stake uint u5000) ;; Minimum stake for alert submission
(define-data-var verification-reward uint u100) ;; Reward for successful verification
(define-data-var false-alert-penalty uint u500) ;; Penalty for false alerts
(define-data-var subscription-fee uint u1000) ;; Fee to subscribe to alerts

;; Data Maps
(define-map alerts
  { alert-id: uint }
  {
    submitter: principal,
    transaction-id: uint,
    alert-type: (string-ascii 30),
    severity: uint,
    status: uint,
    risk-score: uint,
    submission-height: uint,
    verification-count: uint,
    rejection-count: uint,
    description: (string-ascii 200),
    reward-claimed: bool
  }
)

(define-map alert-verifications
  { alert-id: uint, verifier: principal }
  {
    verified: bool,
    verification-height: uint,
    stake-amount: uint,
    reward-earned: uint
  }
)

(define-map user-reputation
  { user: principal }
  {
    total-alerts: uint,
    correct-alerts: uint,
    false-alerts: uint,
    reputation-score: uint,
    total-stake: uint,
    rewards-earned: uint,
    penalties-paid: uint
  }
)

(define-map alert-subscriptions
  { subscriber: principal }
  {
    active: bool,
    subscription-height: uint,
    alert-types: (list 5 (string-ascii 30)),
    severity-threshold: uint,
    notifications-received: uint
  }
)

(define-map validator-pool
  { validator: principal }
  {
    active: bool,
    stake-amount: uint,
    validations-performed: uint,
    accuracy-rate: uint,
    registration-height: uint
  }
)

(define-map alert-history
  { user: principal, alert-index: uint }
  { alert-id: uint }
)

;; Public Functions

;; Submit a fraud alert
(define-public (submit-alert 
    (transaction-id uint)
    (alert-type (string-ascii 30))
    (severity uint)
    (risk-score uint)
    (description (string-ascii 200))
  )
  (let (
    (alert-id (var-get next-alert-id))
    (stake-required (var-get minimum-stake))
    (current-height stacks-block-height)
  )
    (asserts! (and (>= severity SEVERITY-LOW) (<= severity SEVERITY-CRITICAL)) ERR-INVALID-INPUT)
    (asserts! (> risk-score u0) ERR-INVALID-INPUT)
    (asserts! (>= (stx-get-balance tx-sender) stake-required) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-required tx-sender (as-contract tx-sender)))
    
    ;; Create alert
    (map-set alerts
      { alert-id: alert-id }
      {
        submitter: tx-sender,
        transaction-id: transaction-id,
        alert-type: alert-type,
        severity: severity,
        status: STATUS-PENDING,
        risk-score: risk-score,
        submission-height: current-height,
        verification-count: u0,
        rejection-count: u0,
        description: description,
        reward-claimed: false
      }
    )
    
    ;; Update user stats
    (unwrap-panic (update-user-reputation tx-sender "submit" true))
    
    ;; Notify subscribers
    (unwrap-panic (notify-subscribers alert-id))
    
    (var-set next-alert-id (+ alert-id u1))
    (ok alert-id)
  )
)

;; Verify an alert
(define-public (verify-alert (alert-id uint) (is-valid bool))
  (let (
    (alert-info (unwrap! (map-get? alerts { alert-id: alert-id }) ERR-NOT-FOUND))
    (current-height stacks-block-height)
    (expiry-height (+ (get submission-height alert-info) (var-get alert-expiry-blocks)))
    (stake-amount (var-get minimum-stake))
  )
    (asserts! (is-eq (get status alert-info) STATUS-PENDING) ERR-ALREADY-VERIFIED)
    (asserts! (< current-height expiry-height) ERR-ALERT-EXPIRED)
    (asserts! (is-none (map-get? alert-verifications { alert-id: alert-id, verifier: tx-sender })) ERR-ALREADY-VERIFIED)
    (asserts! (>= (stx-get-balance tx-sender) stake-amount) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer verification stake
    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
    
    ;; Record verification
    (map-set alert-verifications
      { alert-id: alert-id, verifier: tx-sender }
      {
        verified: is-valid,
        verification-height: current-height,
        stake-amount: stake-amount,
        reward-earned: u0
      }
    )
    
    ;; Update alert counts
    (let (
      (new-verification-count (if is-valid (+ (get verification-count alert-info) u1) (get verification-count alert-info)))
      (new-rejection-count (if (not is-valid) (+ (get rejection-count alert-info) u1) (get rejection-count alert-info)))
    )
      (map-set alerts
        { alert-id: alert-id }
        (merge alert-info {
          verification-count: new-verification-count,
          rejection-count: new-rejection-count
        })
      )
      
      ;; Check if alert should be finalized
      (unwrap-panic (check-alert-finalization alert-id))
    )
    
    (ok true)
  )
)

;; Subscribe to fraud alerts
(define-public (subscribe-to-alerts 
    (alert-types (list 5 (string-ascii 30)))
    (severity-threshold uint)
  )
  (let (
    (subscription-cost (var-get subscription-fee))
  )
    (asserts! (>= (stx-get-balance tx-sender) subscription-cost) ERR-INSUFFICIENT-BALANCE)
    (asserts! (and (>= severity-threshold SEVERITY-LOW) (<= severity-threshold SEVERITY-CRITICAL)) ERR-INVALID-INPUT)
    
    ;; Pay subscription fee
    (try! (stx-transfer? subscription-cost tx-sender (as-contract tx-sender)))
    
    ;; Create subscription
    (map-set alert-subscriptions
      { subscriber: tx-sender }
      {
        active: true,
        subscription-height: stacks-block-height,
        alert-types: alert-types,
        severity-threshold: severity-threshold,
        notifications-received: u0
      }
    )
    
    (ok true)
  )
)

;; Register as validator
(define-public (register-validator)
  (let (
    (stake-required (* (var-get minimum-stake) u2)) ;; Double minimum stake for validators
  )
    (asserts! (>= (stx-get-balance tx-sender) stake-required) ERR-INSUFFICIENT-BALANCE)
    (asserts! (is-none (map-get? validator-pool { validator: tx-sender })) ERR-ALREADY-VERIFIED)
    
    ;; Transfer validator stake
    (try! (stx-transfer? stake-required tx-sender (as-contract tx-sender)))
    
    ;; Register validator
    (map-set validator-pool
      { validator: tx-sender }
      {
        active: true,
        stake-amount: stake-required,
        validations-performed: u0,
        accuracy-rate: u100, ;; Start with 100% accuracy
        registration-height: stacks-block-height
      }
    )
    
    (ok true)
  )
)

;; Claim rewards for successful verification
(define-public (claim-verification-reward (alert-id uint))
  (let (
    (verification-info (unwrap! (map-get? alert-verifications { alert-id: alert-id, verifier: tx-sender }) ERR-NOT-FOUND))
    (alert-info (unwrap! (map-get? alerts { alert-id: alert-id }) ERR-NOT-FOUND))
  )
    (asserts! (is-eq (get status alert-info) STATUS-VERIFIED) ERR-NOT-FOUND)
    (asserts! (get verified verification-info) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get reward-earned verification-info) u0) ERR-ALREADY-VERIFIED)
    
    (let (
      (reward-amount (var-get verification-reward))
    )
      ;; Transfer reward
      (try! (as-contract (stx-transfer? reward-amount tx-sender tx-sender)))
      
      ;; Update verification record
      (map-set alert-verifications
        { alert-id: alert-id, verifier: tx-sender }
        (merge verification-info { reward-earned: reward-amount })
      )
      
      ;; Update user reputation
      (unwrap-panic (update-user-reputation tx-sender "verify" true))
      
      (ok reward-amount)
    )
  )
)

;; Update contract settings (owner only)
(define-public (update-alert-settings 
    (new-expiry-blocks uint)
    (new-minimum-stake uint)
    (new-verification-reward uint)
  )
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    
    (var-set alert-expiry-blocks new-expiry-blocks)
    (var-set minimum-stake new-minimum-stake)
    (var-set verification-reward new-verification-reward)
    
    (ok true)
  )
)

;; Read-only Functions

;; Get alert details
(define-read-only (get-alert (alert-id uint))
  (map-get? alerts { alert-id: alert-id })
)

;; Get alert verification status
(define-read-only (get-verification (alert-id uint) (verifier principal))
  (map-get? alert-verifications { alert-id: alert-id, verifier: verifier })
)

;; Get user reputation
(define-read-only (get-user-reputation (user principal))
  (map-get? user-reputation { user: user })
)

;; Get subscription details
(define-read-only (get-subscription (subscriber principal))
  (map-get? alert-subscriptions { subscriber: subscriber })
)

;; Get validator information
(define-read-only (get-validator (validator principal))
  (map-get? validator-pool { validator: validator })
)

;; Get alert history for user
(define-read-only (get-alert-history (user principal) (alert-index uint))
  (map-get? alert-history { user: user, alert-index: alert-index })
)

;; Check if user is subscribed to alert type
(define-read-only (is-subscribed-to-alert (subscriber principal) (alert-type (string-ascii 30)) (severity uint))
  (match (map-get? alert-subscriptions { subscriber: subscriber })
    subscription-info 
      (and 
        (get active subscription-info)
        (>= severity (get severity-threshold subscription-info))
        (is-some (index-of (get alert-types subscription-info) alert-type))
      )
    false
  )
)

;; Private Functions

;; Update user reputation based on activity
(define-private (update-user-reputation (user principal) (activity (string-ascii 10)) (successful bool))
  (let (
    (current-rep (default-to 
      { total-alerts: u0, correct-alerts: u0, false-alerts: u0, reputation-score: u50, 
        total-stake: u0, rewards-earned: u0, penalties-paid: u0 }
      (map-get? user-reputation { user: user })
    ))
  )
    (if (is-eq activity "submit")
      (map-set user-reputation
        { user: user }
        (merge current-rep { total-alerts: (+ (get total-alerts current-rep) u1) })
      )
      (if (and (is-eq activity "verify") successful)
        (map-set user-reputation
          { user: user }
          (merge current-rep { 
            correct-alerts: (+ (get correct-alerts current-rep) u1),
            reputation-score: (if (< (+ (get reputation-score current-rep) u5) u100) (+ (get reputation-score current-rep) u5) u100)
          })
        )
        (map-set user-reputation
          { user: user }
          (merge current-rep { 
            false-alerts: (+ (get false-alerts current-rep) u1),
            reputation-score: (if (> (- (get reputation-score current-rep) u10) u0) (- (get reputation-score current-rep) u10) u0)
          })
        )
      )
    )
    (ok true)
  )
)

;; Check if alert should be finalized based on verification counts
(define-private (check-alert-finalization (alert-id uint))
  (let (
    (alert-info (unwrap! (map-get? alerts { alert-id: alert-id }) ERR-NOT-FOUND))
    (verification-threshold u3) ;; Require 3 verifications
  )
    (if (>= (get verification-count alert-info) verification-threshold)
      (begin
        (map-set alerts
          { alert-id: alert-id }
          (merge alert-info { status: STATUS-VERIFIED })
        )
        (ok STATUS-VERIFIED)
      )
      (if (>= (get rejection-count alert-info) verification-threshold)
        (begin
          (map-set alerts
            { alert-id: alert-id }
            (merge alert-info { status: STATUS-REJECTED })
          )
          (ok STATUS-REJECTED)
        )
        (ok STATUS-PENDING)
      )
    )
  )
)

;; Notify subscribers about new alert
(define-private (notify-subscribers (alert-id uint))
  ;; Simplified notification - in real implementation would iterate through subscribers
  ;; and send notifications to those matching criteria
  (ok true)
)

;; Calculate reputation score based on performance
(define-private (calculate-reputation-score (correct uint) (total uint) (false-count uint))
  (if (is-eq total u0)
    u50 ;; Default score
    (let (
      (accuracy-score (/ (* correct u100) total))
      (penalty-score (if (< (* false-count u10) u50) (* false-count u10) u50))
    )
      (if (> (- accuracy-score penalty-score) u0) (- accuracy-score penalty-score) u0)
    )
  )
)
