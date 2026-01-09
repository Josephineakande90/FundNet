;; FundNet - Cooperative Crowdfunding Network
;; A decentralized crowdfunding platform with milestone-based funding and community governance

;; =================================================
;; CONSTANTS AND ERROR CODES
;; =================================================

;; Error codes for various failure scenarios
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_CAMPAIGN_NOT_FOUND (err u101))
(define-constant ERR_CAMPAIGN_ENDED (err u102))
(define-constant ERR_CAMPAIGN_NOT_ENDED (err u103))
(define-constant ERR_CAMPAIGN_FUNDED (err u104))
(define-constant ERR_INSUFFICIENT_FUNDS (err u105))
(define-constant ERR_ALREADY_VOTED (err u106))
(define-constant ERR_MILESTONE_NOT_FOUND (err u107))
(define-constant ERR_MILESTONE_NOT_SUBMITTED (err u108))
(define-constant ERR_MILESTONE_ALREADY_APPROVED (err u109))
(define-constant ERR_NO_CONTRIBUTION (err u110))
(define-constant ERR_INVALID_AMOUNT (err u111))
(define-constant ERR_CAMPAIGN_ACTIVE (err u112))

;; Platform configuration constants
(define-constant PLATFORM_FEE_BPS u250) ;; 2.5% platform fee
(define-constant MIN_CAMPAIGN_DURATION u144) ;; Minimum 144 blocks (~1 day)
(define-constant MAX_CAMPAIGN_DURATION u14400) ;; Maximum 14400 blocks (~100 days)
(define-constant MIN_FUNDING_GOAL u1000000) ;; Minimum 1 STX goal
(define-constant VOTING_PERIOD u2016) ;; Voting period of ~2 weeks
(define-constant QUORUM_THRESHOLD u51) ;; 51% quorum for milestone approval

;; Contract owner for administrative functions
(define-constant CONTRACT_OWNER tx-sender)

;; =================================================
;; DATA STRUCTURES
;; =================================================

;; Campaign status enumeration
(define-constant STATUS_ACTIVE u1)
(define-constant STATUS_SUCCESSFUL u2)
(define-constant STATUS_FAILED u3)
(define-constant STATUS_CANCELLED u4)

;; Milestone status enumeration
(define-constant MILESTONE_PENDING u1)
(define-constant MILESTONE_SUBMITTED u2)
(define-constant MILESTONE_APPROVED u3)
(define-constant MILESTONE_REJECTED u4)

;; Global campaign counter
(define-data-var next-campaign-id uint u1)
(define-data-var next-milestone-id uint u1)

;; Campaign data structure
(define-map campaigns
  uint ;; campaign-id
  {
    creator: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    funding-goal: uint,
    current-funding: uint,
    end-block: uint,
    status: uint,
    milestone-count: uint,
    approved-milestones: uint,
    total-backers: uint
  }
)

;; Individual contributions tracking
(define-map contributions
  { campaign-id: uint, backer: principal }
  {
    amount: uint,
    block-height: uint,
    refunded: bool
  }
)

;; Campaign milestones
(define-map milestones
  uint ;; milestone-id
  {
    campaign-id: uint,
    milestone-index: uint,
    title: (string-ascii 100),
    description: (string-ascii 300),
    funding-amount: uint,
    status: uint,
    submission-block: (optional uint),
    voting-end-block: (optional uint),
    yes-votes: uint,
    no-votes: uint,
    total-voting-power: uint
  }
)

;; Milestone voting records
(define-map milestone-votes
  { milestone-id: uint, voter: principal }
  {
    vote: bool, ;; true for yes, false for no
    voting-power: uint,
    block-height: uint
  }
)

;; Backer list for each campaign
(define-map campaign-backers
  { campaign-id: uint, backer: principal }
  bool
)

;; Platform statistics
(define-data-var total-campaigns uint u0)
(define-data-var total-funding uint u0)
(define-data-var platform-fees uint u0)

;; =================================================
;; PRIVATE FUNCTIONS
;; =================================================

;; Calculate platform fee for a given amount
(define-private (calculate-platform-fee (amount uint))
  (/ (* amount PLATFORM_FEE_BPS) u10000)
)

;; Check if a campaign exists
(define-private (campaign-exists (campaign-id uint))
  (is-some (map-get? campaigns campaign-id))
)

;; Get campaign or return error
(define-private (get-campaign-or-fail (campaign-id uint))
  (match (map-get? campaigns campaign-id)
    campaign (ok campaign)
    ERR_CAMPAIGN_NOT_FOUND
  )
)

;; Check if campaign is active
(define-private (is-campaign-active (campaign-id uint))
  (match (get-campaign-or-fail campaign-id)
    ok-campaign (and 
                  (is-eq (get status ok-campaign) STATUS_ACTIVE)
                  (< stacks-block-height (get end-block ok-campaign))
                )
    err-val false
  )
)

;; Check if campaign has ended
(define-private (is-campaign-ended (campaign-id uint))
  (match (get-campaign-or-fail campaign-id)
    ok-campaign (>= stacks-block-height (get end-block ok-campaign))
    err-val true
  )
)

;; Check if campaign reached funding goal
(define-private (is-campaign-funded (campaign-id uint))
  (match (get-campaign-or-fail campaign-id)
    ok-campaign (>= (get current-funding ok-campaign) (get funding-goal ok-campaign))
    err-val false
  )
)

;; Calculate voting power based on contribution
(define-private (calculate-voting-power (contribution-amount uint) (total-campaign-funding uint))
  (if (> total-campaign-funding u0)
    (/ (* contribution-amount u10000) total-campaign-funding)
    u0
  )
)

;; Update campaign status based on conditions
(define-private (update-campaign-status (campaign-id uint))
  (match (get-campaign-or-fail campaign-id)
    ok-campaign
      (let ((is-ended (is-campaign-ended campaign-id))
            (is-funded (is-campaign-funded campaign-id))
            (current-status (get status ok-campaign)))
        (if (and is-ended (is-eq current-status STATUS_ACTIVE))
          (map-set campaigns campaign-id
            (merge ok-campaign {
              status: (if is-funded STATUS_SUCCESSFUL STATUS_FAILED)
            })
          )
          true
        )
      )
    err-val false
  )
)

;; =================================================
;; PUBLIC FUNCTIONS - CAMPAIGN MANAGEMENT
;; =================================================

;; Create a new crowdfunding campaign
(define-public (create-campaign 
  (title (string-ascii 100))
  (description (string-ascii 500))
  (funding-goal uint)
  (duration uint)
  (milestone-titles (list 10 (string-ascii 100)))
  (milestone-descriptions (list 10 (string-ascii 300)))
  (milestone-amounts (list 10 uint))
)
  (let ((campaign-id (var-get next-campaign-id))
        (end-block (+ stacks-block-height duration))
        (total-milestone-amount (fold + milestone-amounts u0)))
    
    ;; Validate inputs
    (asserts! (>= funding-goal MIN_FUNDING_GOAL) ERR_INVALID_AMOUNT)
    (asserts! (and (>= duration MIN_CAMPAIGN_DURATION) 
                   (<= duration MAX_CAMPAIGN_DURATION)) ERR_INVALID_AMOUNT)
    (asserts! (is-eq funding-goal total-milestone-amount) ERR_INVALID_AMOUNT)
    (asserts! (> (len milestone-titles) u0) ERR_INVALID_AMOUNT)
    (asserts! (is-eq (len milestone-titles) (len milestone-descriptions)) ERR_INVALID_AMOUNT)
    (asserts! (is-eq (len milestone-titles) (len milestone-amounts)) ERR_INVALID_AMOUNT)
    
    ;; Create campaign
    (map-set campaigns campaign-id {
      creator: tx-sender,
      title: title,
      description: description,
      funding-goal: funding-goal,
      current-funding: u0,
      end-block: end-block,
      status: STATUS_ACTIVE,
      milestone-count: (len milestone-titles),
      approved-milestones: u0,
      total-backers: u0
    })
    
    ;; Create milestones
    (map create-milestone-for-campaign 
         milestone-titles
         milestone-descriptions
         milestone-amounts
         (list campaign-id campaign-id campaign-id campaign-id campaign-id 
               campaign-id campaign-id campaign-id campaign-id campaign-id))
    
    ;; Update counters
    (var-set next-campaign-id (+ campaign-id u1))
    (var-set total-campaigns (+ (var-get total-campaigns) u1))
    
    (ok campaign-id)
  )
)

;; Helper function to create milestones for a campaign
(define-private (create-milestone-for-campaign 
  (title (string-ascii 100))
  (description (string-ascii 300))
  (amount uint)
  (campaign-id uint)
)
  (let ((milestone-id (var-get next-milestone-id))
        (milestone-index (var-get next-milestone-id)))
    (map-set milestones milestone-id {
      campaign-id: campaign-id,
      milestone-index: milestone-index,
      title: title,
      description: description,
      funding-amount: amount,
      status: MILESTONE_PENDING,
      submission-block: none,
      voting-end-block: none,
      yes-votes: u0,
      no-votes: u0,
      total-voting-power: u0
    })
    (var-set next-milestone-id (+ milestone-id u1))
    milestone-id
  )
)

;; Contribute STX to a campaign
(define-public (contribute-to-campaign (campaign-id uint) (amount uint))
  (let ((campaign (try! (get-campaign-or-fail campaign-id)))
        (existing-contribution (default-to 
                                 { amount: u0, block-height: u0, refunded: false }
                                 (map-get? contributions { campaign-id: campaign-id, backer: tx-sender })))
        (is-new-backer (is-eq (get amount existing-contribution) u0))
        (platform-fee (calculate-platform-fee amount))
        (net-contribution (- amount platform-fee)))
    
    ;; Validate contribution
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (is-campaign-active campaign-id) ERR_CAMPAIGN_ENDED)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update contribution record
    (map-set contributions 
             { campaign-id: campaign-id, backer: tx-sender }
             {
               amount: (+ (get amount existing-contribution) net-contribution),
               block-height: stacks-block-height,
               refunded: false
             })
    
    ;; Add to backer list if new
    (if is-new-backer
      (map-set campaign-backers 
               { campaign-id: campaign-id, backer: tx-sender } 
               true)
      true
    )
    
    ;; Update campaign funding
    (map-set campaigns campaign-id
      (merge campaign {
        current-funding: (+ (get current-funding campaign) net-contribution),
        total-backers: (if is-new-backer 
                         (+ (get total-backers campaign) u1) 
                         (get total-backers campaign))
      })
    )
    
    ;; Update platform statistics
    (var-set total-funding (+ (var-get total-funding) net-contribution))
    (var-set platform-fees (+ (var-get platform-fees) platform-fee))
    
    ;; Update campaign status if needed
    (update-campaign-status campaign-id)
    
    (ok net-contribution)
  )
)

;; =================================================
;; PUBLIC FUNCTIONS - MILESTONE MANAGEMENT
;; =================================================

;; Submit milestone for community review
(define-public (submit-milestone (milestone-id uint) (evidence (string-ascii 200)))
  (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR_MILESTONE_NOT_FOUND))
        (campaign (try! (get-campaign-or-fail (get campaign-id milestone)))))
    
    ;; Validate submission
    (asserts! (is-eq tx-sender (get creator campaign)) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status milestone) MILESTONE_PENDING) ERR_MILESTONE_NOT_SUBMITTED)
    (asserts! (is-campaign-funded (get campaign-id milestone)) ERR_CAMPAIGN_NOT_ENDED)
    
    ;; Update milestone status
    (map-set milestones milestone-id
      (merge milestone {
        status: MILESTONE_SUBMITTED,
        submission-block: (some stacks-block-height),
        voting-end-block: (some (+ stacks-block-height VOTING_PERIOD))
      })
    )
    
    (ok true)
  )
)

;; Vote on milestone completion
(define-public (vote-on-milestone (milestone-id uint) (approve bool))
  (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR_MILESTONE_NOT_FOUND))
        (campaign (try! (get-campaign-or-fail (get campaign-id milestone))))
        (contribution (unwrap! (map-get? contributions 
                                        { campaign-id: (get campaign-id milestone), 
                                          backer: tx-sender }) 
                               ERR_NO_CONTRIBUTION))
        (voting-power (calculate-voting-power 
                       (get amount contribution) 
                       (get current-funding campaign))))
    
    ;; Validate voting conditions
    (asserts! (is-eq (get status milestone) MILESTONE_SUBMITTED) ERR_MILESTONE_NOT_SUBMITTED)
    (asserts! (< stacks-block-height
                 (unwrap! (get voting-end-block milestone) ERR_MILESTONE_NOT_SUBMITTED)) 
              ERR_CAMPAIGN_ENDED)
    (asserts! (is-none (map-get? milestone-votes 
                                { milestone-id: milestone-id, voter: tx-sender })) 
              ERR_ALREADY_VOTED)
    
    ;; Record vote
    (map-set milestone-votes
             { milestone-id: milestone-id, voter: tx-sender }
             {
               vote: approve,
               voting-power: voting-power,
               block-height: stacks-block-height
             })
    
    ;; Update milestone vote counts
    (map-set milestones milestone-id
      (merge milestone {
        yes-votes: (if approve 
                     (+ (get yes-votes milestone) voting-power) 
                     (get yes-votes milestone)),
        no-votes: (if approve 
                    (get no-votes milestone) 
                    (+ (get no-votes milestone) voting-power)),
        total-voting-power: (+ (get total-voting-power milestone) voting-power)
      })
    )
    
    (ok voting-power)
  )
)

;; Finalize milestone voting and release funds if approved
(define-public (finalize-milestone (milestone-id uint))
  (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR_MILESTONE_NOT_FOUND))
        (campaign (try! (get-campaign-or-fail (get campaign-id milestone))))
        (voting-ended (>= stacks-block-height
                         (unwrap! (get voting-end-block milestone) ERR_MILESTONE_NOT_SUBMITTED)))
        (yes-percentage (if (> (get total-voting-power milestone) u0)
                         (/ (* (get yes-votes milestone) u100) 
                            (get total-voting-power milestone))
                         u0))
        (is-approved (>= yes-percentage QUORUM_THRESHOLD)))
    
    ;; Validate finalization conditions
    (asserts! (is-eq (get status milestone) MILESTONE_SUBMITTED) ERR_MILESTONE_NOT_SUBMITTED)
    (asserts! voting-ended ERR_CAMPAIGN_ACTIVE)
    
    ;; Update milestone status
    (map-set milestones milestone-id
      (merge milestone {
        status: (if is-approved MILESTONE_APPROVED MILESTONE_REJECTED)
      })
    )
    
    ;; Release funds if approved
    (if is-approved
      (begin
        (try! (as-contract (stx-transfer? 
                           (get funding-amount milestone) 
                           tx-sender 
                           (get creator campaign))))
        (map-set campaigns (get campaign-id milestone)
          (merge campaign {
            approved-milestones: (+ (get approved-milestones campaign) u1)
          })
        )
      )
      true
    )
    
    (ok is-approved)
  )
)

;; =================================================
;; PUBLIC FUNCTIONS - REFUND MANAGEMENT
;; =================================================

;; Request refund for failed campaign
(define-public (request-refund (campaign-id uint))
  (let ((campaign (try! (get-campaign-or-fail campaign-id)))
        (contribution (unwrap! (map-get? contributions 
                                        { campaign-id: campaign-id, backer: tx-sender }) 
                               ERR_NO_CONTRIBUTION)))
    
    ;; Validate refund conditions
    (asserts! (is-campaign-ended campaign-id) ERR_CAMPAIGN_ACTIVE)
    (asserts! (not (is-campaign-funded campaign-id)) ERR_CAMPAIGN_FUNDED)
    (asserts! (not (get refunded contribution)) ERR_UNAUTHORIZED)
    
    ;; Process refund
    (try! (as-contract (stx-transfer? 
                       (get amount contribution) 
                       tx-sender 
                       tx-sender)))
    
    ;; Mark as refunded
    (map-set contributions
             { campaign-id: campaign-id, backer: tx-sender }
             (merge contribution { refunded: true }))
    
    (ok (get amount contribution))
  )
)

;; =================================================
;; READ-ONLY FUNCTIONS
;; =================================================

;; Get campaign details
(define-read-only (get-campaign (campaign-id uint))
  (map-get? campaigns campaign-id)
)

;; Get contribution details
(define-read-only (get-contribution (campaign-id uint) (backer principal))
  (map-get? contributions { campaign-id: campaign-id, backer: backer })
)

;; Get milestone details
(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones milestone-id)
)

;; Get milestone vote
(define-read-only (get-milestone-vote (milestone-id uint) (voter principal))
  (map-get? milestone-votes { milestone-id: milestone-id, voter: voter })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
  {
    total-campaigns: (var-get total-campaigns),
    total-funding: (var-get total-funding),
    platform-fees: (var-get platform-fees),
    next-campaign-id: (var-get next-campaign-id)
  }
)

;; Check if user is campaign backer
(define-read-only (is-campaign-backer (campaign-id uint) (user principal))
  (default-to false (map-get? campaign-backers { campaign-id: campaign-id, backer: user }))
)
