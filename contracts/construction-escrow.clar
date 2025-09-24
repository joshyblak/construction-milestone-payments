;; Construction Escrow Contract
;; Hold project funds and release payments upon verified milestone completion

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INVALID_AMOUNT (err u102))
(define-constant ERR_INSUFFICIENT_BALANCE (err u103))
(define-constant ERR_INVALID_STATUS (err u104))
(define-constant ERR_MILESTONE_NOT_COMPLETED (err u105))
(define-constant ERR_PROJECT_NOT_ACTIVE (err u106))
(define-constant ERR_ALREADY_VERIFIED (err u107))
(define-constant ERR_DISPUTE_ACTIVE (err u108))
(define-constant ERR_DEADLINE_PASSED (err u109))
(define-constant ERR_INVALID_PERCENTAGE (err u110))

;; Project Status Constants
(define-constant PROJECT_ACTIVE u1)
(define-constant PROJECT_COMPLETED u2)
(define-constant PROJECT_CANCELLED u3)
(define-constant PROJECT_DISPUTED u4)

;; Milestone Status Constants
(define-constant MILESTONE_PENDING u1)
(define-constant MILESTONE_SUBMITTED u2)
(define-constant MILESTONE_VERIFIED u3)
(define-constant MILESTONE_PAID u4)
(define-constant MILESTONE_DISPUTED u5)

;; Data Variables
(define-data-var next-project-id uint u1)
(define-data-var next-milestone-id uint u1)
(define-data-var platform-fee uint u250) ;; 2.5% fee (250/10000)
(define-data-var admin principal CONTRACT_OWNER)
(define-data-var total-escrowed uint u0)
(define-data-var total-released uint u0)

;; Data Maps
(define-map construction-projects
  { project-id: uint }
  {
    owner: principal,
    contractor: principal,
    verifier: (optional principal),
    project-name: (string-ascii 100),
    description: (string-ascii 500),
    total-budget: uint,
    escrowed-amount: uint,
    released-amount: uint,
    start-date: uint,
    expected-completion: uint,
    status: uint,
    created-at: uint
  }
)

(define-map project-milestones
  { milestone-id: uint }
  {
    project-id: uint,
    milestone-name: (string-ascii 100),
    description: (string-ascii 300),
    payment-percentage: uint,
    payment-amount: uint,
    deadline: uint,
    status: uint,
    submitted-evidence: (optional (string-ascii 200)),
    verification-notes: (optional (string-ascii 300)),
    submitted-at: (optional uint),
    verified-at: (optional uint),
    paid-at: (optional uint)
  }
)

(define-map project-participants
  { project-id: uint, participant: principal }
  { role: (string-ascii 20), authorized: bool }
)

(define-map milestone-payments
  { payment-id: uint }
  {
    project-id: uint,
    milestone-id: uint,
    recipient: principal,
    amount: uint,
    platform-fee: uint,
    paid-at: uint
  }
)

(define-map dispute-records
  { dispute-id: uint }
  {
    project-id: uint,
    milestone-id: (optional uint),
    initiator: principal,
    reason: (string-ascii 300),
    status: (string-ascii 20),
    resolution: (optional (string-ascii 300)),
    created-at: uint,
    resolved-at: (optional uint)
  }
)

(define-map project-statistics
  { project-id: uint }
  {
    total-milestones: uint,
    completed-milestones: uint,
    disputed-milestones: uint,
    on-time-completion-rate: uint,
    average-verification-time: uint
  }
)

;; Private Functions

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee)) u10000)
)

(define-private (is-project-participant (project-id uint) (user principal))
  (is-some (map-get? project-participants { project-id: project-id, participant: user }))
)

(define-private (update-project-statistics (project-id uint) (milestone-completed bool))
  (let (
    (current-stats (default-to 
      { total-milestones: u0, completed-milestones: u0, disputed-milestones: u0, on-time-completion-rate: u100, average-verification-time: u0 }
      (map-get? project-statistics { project-id: project-id })
    ))
  )
    (map-set project-statistics
      { project-id: project-id }
      {
        total-milestones: (get total-milestones current-stats),
        completed-milestones: (if milestone-completed (+ (get completed-milestones current-stats) u1) (get completed-milestones current-stats)),
        disputed-milestones: (get disputed-milestones current-stats),
        on-time-completion-rate: (get on-time-completion-rate current-stats),
        average-verification-time: (get average-verification-time current-stats)
      }
    )
  )
)

;; Public Functions

;; Create new construction project
(define-public (create-project
  (project-name (string-ascii 100))
  (description (string-ascii 500))
  (contractor principal)
  (total-budget uint)
  (expected-completion uint)
)
  (let (
    (project-id (var-get next-project-id))
  )
    (asserts! (> total-budget u0) ERR_INVALID_AMOUNT)
    (asserts! (> expected-completion block-height) ERR_DEADLINE_PASSED)
    (asserts! (not (is-eq tx-sender contractor)) ERR_UNAUTHORIZED)
    
    ;; Create project entry
    (map-set construction-projects
      { project-id: project-id }
      {
        owner: tx-sender,
        contractor: contractor,
        verifier: none,
        project-name: project-name,
        description: description,
        total-budget: total-budget,
        escrowed-amount: u0,
        released-amount: u0,
        start-date: block-height,
        expected-completion: expected-completion,
        status: PROJECT_ACTIVE,
        created-at: block-height
      }
    )
    
    ;; Add project participants
    (map-set project-participants
      { project-id: project-id, participant: tx-sender }
      { role: "owner", authorized: true }
    )
    
    (map-set project-participants
      { project-id: project-id, participant: contractor }
      { role: "contractor", authorized: true }
    )
    
    ;; Initialize project statistics
    (map-set project-statistics
      { project-id: project-id }
      {
        total-milestones: u0,
        completed-milestones: u0,
        disputed-milestones: u0,
        on-time-completion-rate: u100,
        average-verification-time: u0
      }
    )
    
    (var-set next-project-id (+ project-id u1))
    (ok project-id)
  )
)

;; Deposit funds into project escrow
(define-public (deposit-funds (project-id uint) (amount uint))
  (let (
    (project (unwrap! (map-get? construction-projects { project-id: project-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get owner project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update project with escrowed amount
    (map-set construction-projects
      { project-id: project-id }
      (merge project { escrowed-amount: (+ (get escrowed-amount project) amount) })
    )
    
    ;; Update total escrowed amount
    (var-set total-escrowed (+ (var-get total-escrowed) amount))
    
    (ok true)
  )
)

;; Add milestone to project
(define-public (add-milestone
  (project-id uint)
  (milestone-name (string-ascii 100))
  (description (string-ascii 300))
  (payment-percentage uint)
  (deadline uint)
)
  (let (
    (project (unwrap! (map-get? construction-projects { project-id: project-id }) ERR_NOT_FOUND))
    (milestone-id (var-get next-milestone-id))
    (payment-amount (/ (* (get total-budget project) payment-percentage) u10000))
  )
    (asserts! (is-eq tx-sender (get owner project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    (asserts! (and (> payment-percentage u0) (<= payment-percentage u10000)) ERR_INVALID_PERCENTAGE)
    (asserts! (> deadline block-height) ERR_DEADLINE_PASSED)
    
    ;; Create milestone
    (map-set project-milestones
      { milestone-id: milestone-id }
      {
        project-id: project-id,
        milestone-name: milestone-name,
        description: description,
        payment-percentage: payment-percentage,
        payment-amount: payment-amount,
        deadline: deadline,
        status: MILESTONE_PENDING,
        submitted-evidence: none,
        verification-notes: none,
        submitted-at: none,
        verified-at: none,
        paid-at: none
      }
    )
    
    ;; Update project statistics
    (let (
      (current-stats (unwrap-panic (map-get? project-statistics { project-id: project-id })))
    )
      (map-set project-statistics
        { project-id: project-id }
        (merge current-stats { total-milestones: (+ (get total-milestones current-stats) u1) })
      )
    )
    
    (var-set next-milestone-id (+ milestone-id u1))
    (ok milestone-id)
  )
)

;; Assign verifier to project
(define-public (assign-verifier (project-id uint) (verifier principal))
  (let (
    (project (unwrap! (map-get? construction-projects { project-id: project-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get owner project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    
    ;; Update project with verifier
    (map-set construction-projects
      { project-id: project-id }
      (merge project { verifier: (some verifier) })
    )
    
    ;; Add verifier as participant
    (map-set project-participants
      { project-id: project-id, participant: verifier }
      { role: "verifier", authorized: true }
    )
    
    (ok true)
  )
)

;; Submit milestone for verification
(define-public (submit-milestone (milestone-id uint) (evidence (string-ascii 200)))
  (let (
    (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR_NOT_FOUND))
    (project (unwrap! (map-get? construction-projects { project-id: (get project-id milestone) }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get contractor project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status milestone) MILESTONE_PENDING) ERR_INVALID_STATUS)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    
    ;; Update milestone status
    (map-set project-milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: MILESTONE_SUBMITTED,
        submitted-evidence: (some evidence),
        submitted-at: (some block-height)
      })
    )
    
    (ok true)
  )
)

;; Verify milestone completion
(define-public (verify-milestone (milestone-id uint) (verification-notes (string-ascii 300)))
  (let (
    (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR_NOT_FOUND))
    (project (unwrap! (map-get? construction-projects { project-id: (get project-id milestone) }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (unwrap! (get verifier project) ERR_UNAUTHORIZED)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status milestone) MILESTONE_SUBMITTED) ERR_INVALID_STATUS)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    
    ;; Update milestone status
    (map-set project-milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: MILESTONE_VERIFIED,
        verification-notes: (some verification-notes),
        verified-at: (some block-height)
      })
    )
    
    ;; Update project statistics
    (update-project-statistics (get project-id milestone) true)
    
    (ok true)
  )
)

;; Release payment for verified milestone
(define-public (release-payment (milestone-id uint))
  (let (
    (milestone (unwrap! (map-get? project-milestones { milestone-id: milestone-id }) ERR_NOT_FOUND))
    (project (unwrap! (map-get? construction-projects { project-id: (get project-id milestone) }) ERR_NOT_FOUND))
    (payment-amount (get payment-amount milestone))
    (fee-amount (calculate-platform-fee payment-amount))
    (net-payment (- payment-amount fee-amount))
  )
    (asserts! (or (is-eq tx-sender (get owner project)) (is-eq tx-sender (var-get admin))) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status milestone) MILESTONE_VERIFIED) ERR_MILESTONE_NOT_COMPLETED)
    (asserts! (>= (get escrowed-amount project) payment-amount) ERR_INSUFFICIENT_BALANCE)
    
    ;; Update milestone status
    (map-set project-milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: MILESTONE_PAID,
        paid-at: (some block-height)
      })
    )
    
    ;; Update project balances
    (map-set construction-projects
      { project-id: (get project-id milestone) }
      (merge project {
        escrowed-amount: (- (get escrowed-amount project) payment-amount),
        released-amount: (+ (get released-amount project) payment-amount)
      })
    )
    
    ;; Update global statistics
    (var-set total-released (+ (var-get total-released) payment-amount))
    
    ;; Record payment
    (map-set milestone-payments
      { payment-id: milestone-id }
      {
        project-id: (get project-id milestone),
        milestone-id: milestone-id,
        recipient: (get contractor project),
        amount: net-payment,
        platform-fee: fee-amount,
        paid-at: block-height
      }
    )
    
    (ok net-payment)
  )
)

;; Cancel project (owner only)
(define-public (cancel-project (project-id uint))
  (let (
    (project (unwrap! (map-get? construction-projects { project-id: project-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (get owner project)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status project) PROJECT_ACTIVE) ERR_PROJECT_NOT_ACTIVE)
    
    ;; Update project status
    (map-set construction-projects
      { project-id: project-id }
      (merge project { status: PROJECT_CANCELLED })
    )
    
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-project (project-id uint))
  (map-get? construction-projects { project-id: project-id })
)

(define-read-only (get-milestone (milestone-id uint))
  (map-get? project-milestones { milestone-id: milestone-id })
)

(define-read-only (get-project-statistics (project-id uint))
  (map-get? project-statistics { project-id: project-id })
)

(define-read-only (get-payment-record (payment-id uint))
  (map-get? milestone-payments { payment-id: payment-id })
)

(define-read-only (get-platform-stats)
  {
    total-projects: (- (var-get next-project-id) u1),
    total-milestones: (- (var-get next-milestone-id) u1),
    total-escrowed: (var-get total-escrowed),
    total-released: (var-get total-released),
    platform-fee: (var-get platform-fee)
  }
)

(define-read-only (is-project-owner (project-id uint) (user principal))
  (match (map-get? construction-projects { project-id: project-id })
    project (is-eq user (get owner project))
    false
  )
)

(define-read-only (is-project-contractor (project-id uint) (user principal))
  (match (map-get? construction-projects { project-id: project-id })
    project (is-eq user (get contractor project))
    false
  )
)

;; Admin Functions

(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender (var-get admin)) ERR_UNAUTHORIZED)
    (asserts! (<= new-fee u1000) ERR_INVALID_PERCENTAGE) ;; Max 10% fee
    (var-set platform-fee new-fee)
    (ok true)
  )
)

(define-public (emergency-pause-project (project-id uint))
  (let (
    (project (unwrap! (map-get? construction-projects { project-id: project-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender (var-get admin)) ERR_UNAUTHORIZED)
    
    (map-set construction-projects
      { project-id: project-id }
      (merge project { status: PROJECT_DISPUTED })
    )
    
    (ok true)
  )
)
