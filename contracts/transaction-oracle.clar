;; Transaction Oracle Contract
;; Smart contract to collect and feed live blockchain transaction data to AI models
;; Maintains transaction history, computes risk scores, and provides data access controls

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-OWNER-ONLY (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-INVALID-INPUT (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-UNAUTHORIZED (err u104))
(define-constant ERR-MODEL-NOT-REGISTERED (err u105))
(define-constant ERR-ALREADY-EXISTS (err u106))

;; Data Variables
(define-data-var next-transaction-id uint u1)
(define-data-var next-model-id uint u1)
(define-data-var oracle-fee uint u1000) ;; Fee in microSTX
(define-data-var minimum-stake uint u10000) ;; Minimum stake for AI model registration

;; Data Maps
(define-map transactions
  { tx-id: uint }
  {
    sender: principal,
    recipient: principal,
    amount: uint,
    timestamp: uint,
    risk-score: uint,
    analyzed: bool,
    block-height: uint,
    transaction-type: (string-ascii 20)
  }
)

(define-map ai-models
  { model-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    accuracy-score: uint,
    total-predictions: uint,
    correct-predictions: uint,
    stake-amount: uint,
    active: bool,
    registration-height: uint
  }
)

(define-map model-weights
  { model-id: uint, feature: (string-ascii 30) }
  { weight: int }
)

(define-map transaction-features
  { tx-id: uint }
  {
    velocity-score: uint,
    amount-anomaly: uint,
    frequency-score: uint,
    time-pattern: uint,
    address-reputation: uint
  }
)

(define-map authorized-oracles
  { oracle: principal }
  { authorized: bool, registration-height: uint }
)

(define-map user-transaction-history
  { user: principal, tx-index: uint }
  { tx-id: uint }
)

;; Public Functions

;; Submit transaction data for analysis
(define-public (submit-transaction 
    (recipient principal) 
    (amount uint) 
    (transaction-type (string-ascii 20))
  )
  (let (
    (tx-id (var-get next-transaction-id))
    (current-height stacks-block-height)
  )
    (asserts! (> amount u0) ERR-INVALID-INPUT)
    
    ;; Store transaction data
    (map-set transactions
      { tx-id: tx-id }
      {
        sender: tx-sender,
        recipient: recipient,
        amount: amount,
        timestamp: stacks-block-height,
        risk-score: u0,
        analyzed: false,
        block-height: current-height,
        transaction-type: transaction-type
      }
    )
    
    ;; Calculate basic features
    (try! (calculate-transaction-features tx-id))
    
    ;; Update transaction counter
    (var-set next-transaction-id (+ tx-id u1))
    
    (ok tx-id)
  )
)

;; Register a new AI model
(define-public (register-ai-model 
    (name (string-ascii 50))
  )
  (let (
    (model-id (var-get next-model-id))
    (stake-required (var-get minimum-stake))
  )
    (asserts! (>= (stx-get-balance tx-sender) stake-required) ERR-INSUFFICIENT-BALANCE)
    
    ;; Transfer stake to contract
    (try! (stx-transfer? stake-required tx-sender (as-contract tx-sender)))
    
    ;; Register the model
    (map-set ai-models
      { model-id: model-id }
      {
        owner: tx-sender,
        name: name,
        accuracy-score: u100, ;; Start with 100% accuracy
        total-predictions: u0,
        correct-predictions: u0,
        stake-amount: stake-required,
        active: true,
        registration-height: stacks-block-height
      }
    )
    
    (var-set next-model-id (+ model-id u1))
    (ok model-id)
  )
)

;; Update model weights for a specific feature
(define-public (update-model-weights 
    (model-id uint) 
    (feature (string-ascii 30)) 
    (weight int)
  )
  (let (
    (model-info (unwrap! (map-get? ai-models { model-id: model-id }) ERR-MODEL-NOT-REGISTERED))
  )
    (asserts! (is-eq (get owner model-info) tx-sender) ERR-UNAUTHORIZED)
    (asserts! (get active model-info) ERR-MODEL-NOT-REGISTERED)
    
    (map-set model-weights
      { model-id: model-id, feature: feature }
      { weight: weight }
    )
    
    (ok true)
  )
)

;; Analyze transaction and compute risk score
(define-public (analyze-transaction (tx-id uint) (model-id uint))
  (let (
    (tx-info (unwrap! (map-get? transactions { tx-id: tx-id }) ERR-NOT-FOUND))
    (model-info (unwrap! (map-get? ai-models { model-id: model-id }) ERR-MODEL-NOT-REGISTERED))
    (features (unwrap! (map-get? transaction-features { tx-id: tx-id }) ERR-NOT-FOUND))
  )
    (asserts! (get active model-info) ERR-MODEL-NOT-REGISTERED)
    (asserts! (not (get analyzed tx-info)) ERR-ALREADY-EXISTS)
    
    ;; Calculate risk score using weighted features
    (let (
      (risk-score (calculate-risk-score tx-id model-id features))
    )
      ;; Update transaction with risk score
      (map-set transactions
        { tx-id: tx-id }
        (merge tx-info { risk-score: risk-score, analyzed: true })
      )
      
      ;; Update model statistics
      (map-set ai-models
        { model-id: model-id }
        (merge model-info { 
          total-predictions: (+ (get total-predictions model-info) u1)
        })
      )
      
      (ok risk-score)
    )
  )
)

;; Authorize oracle for data submission
(define-public (authorize-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    
    (map-set authorized-oracles
      { oracle: oracle }
      { authorized: true, registration-height: stacks-block-height }
    )
    
    (ok true)
  )
)

;; Update oracle fee
(define-public (set-oracle-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-OWNER-ONLY)
    (var-set oracle-fee new-fee)
    (ok true)
  )
)

;; Read-only Functions

;; Get transaction details
(define-read-only (get-transaction (tx-id uint))
  (map-get? transactions { tx-id: tx-id })
)

;; Get risk score for a transaction
(define-read-only (get-risk-score (tx-id uint))
  (match (map-get? transactions { tx-id: tx-id })
    tx-info (ok (get risk-score tx-info))
    ERR-NOT-FOUND
  )
)

;; Get AI model information
(define-read-only (get-ai-model (model-id uint))
  (map-get? ai-models { model-id: model-id })
)

;; Get model weight for specific feature
(define-read-only (get-model-weight (model-id uint) (feature (string-ascii 30)))
  (map-get? model-weights { model-id: model-id, feature: feature })
)

;; Get transaction features
(define-read-only (get-transaction-features (tx-id uint))
  (map-get? transaction-features { tx-id: tx-id })
)

;; Check if oracle is authorized
(define-read-only (is-authorized-oracle (oracle principal))
  (default-to false (get authorized (map-get? authorized-oracles { oracle: oracle })))
)

;; Get current oracle fee
(define-read-only (get-oracle-fee)
  (var-get oracle-fee)
)

;; Get next transaction ID
(define-read-only (get-next-transaction-id)
  (var-get next-transaction-id)
)

;; Private Functions

;; Calculate transaction features for risk assessment
(define-private (calculate-transaction-features (tx-id uint))
  (let (
    (tx-info (unwrap! (map-get? transactions { tx-id: tx-id }) ERR-NOT-FOUND))
    (amount (get amount tx-info))
  )
    (map-set transaction-features
      { tx-id: tx-id }
      {
        velocity-score: (calculate-velocity-score (get sender tx-info)),
        amount-anomaly: (calculate-amount-anomaly amount),
        frequency-score: (calculate-frequency-score (get sender tx-info)),
        time-pattern: (calculate-time-pattern),
        address-reputation: (calculate-address-reputation (get sender tx-info))
      }
    )
    (ok true)
  )
)

;; Calculate velocity score based on recent transactions
(define-private (calculate-velocity-score (user principal))
  ;; Simplified velocity calculation - in real implementation would check recent tx frequency
  u50
)

;; Calculate amount anomaly score
(define-private (calculate-amount-anomaly (amount uint))
  (if (> amount u1000000) ;; 1 STX threshold
    u80 ;; High anomaly
    u20 ;; Low anomaly
  )
)

;; Calculate frequency score
(define-private (calculate-frequency-score (user principal))
  ;; Simplified - would analyze transaction frequency patterns
  u30
)

;; Calculate time pattern score
(define-private (calculate-time-pattern)
  ;; Simplified - would analyze timing patterns
  u25
)

;; Calculate address reputation score
(define-private (calculate-address-reputation (user principal))
  ;; Simplified reputation scoring
  u40
)

;; Calculate final risk score using model weights
(define-private (calculate-risk-score (tx-id uint) (model-id uint) (features {velocity-score: uint, amount-anomaly: uint, frequency-score: uint, time-pattern: uint, address-reputation: uint}))
  (let (
    (velocity-weight (default-to 1 (get weight (map-get? model-weights { model-id: model-id, feature: "velocity" }))))
    (amount-weight (default-to 1 (get weight (map-get? model-weights { model-id: model-id, feature: "amount" }))))
    (frequency-weight (default-to 1 (get weight (map-get? model-weights { model-id: model-id, feature: "frequency" }))))
    (time-weight (default-to 1 (get weight (map-get? model-weights { model-id: model-id, feature: "time" }))))
    (reputation-weight (default-to 1 (get weight (map-get? model-weights { model-id: model-id, feature: "reputation" }))))
  )
    ;; Weighted sum calculation (simplified)
    (/ 
      (+ 
        (* (get velocity-score features) (to-uint velocity-weight))
        (* (get amount-anomaly features) (to-uint amount-weight))
        (* (get frequency-score features) (to-uint frequency-weight))
        (* (get time-pattern features) (to-uint time-weight))
        (* (get address-reputation features) (to-uint reputation-weight))
      )
      u5 ;; Average of 5 features
    )
  )
)
