import Foundation

extension CoopDemo {
    static func registerPages(routes: RouteTable) {
        routes.setRootLayout("CoopLayout")
        routes.setNotFound("CoopNotFound")

        registerLayout()
        registerAuthPages()
        registerPortalPage()

        routes.addPage(PageRoute(pattern: "/login", componentName: "CoopLogin", layouts: ["CoopLayout"], sourceFile: "ui/pages/login.lyns"))
        routes.addPage(PageRoute(pattern: "/signup", componentName: "CoopSignup", layouts: ["CoopLayout"], sourceFile: "ui/pages/signup.lyns"))
        routes.addPage(PageRoute(pattern: "/pending", componentName: "CoopPending", layouts: ["CoopLayout"], sourceFile: "ui/pages/pending.lyns"))

        let portalRoutes: [(String, String, String, String)] = [
            ("/", "dashboard", "Dashboard", "Overview of your balances, active loans, governance alerts, and cooperative activity"),
            ("/balances", "balances", "Balance View", "Member ledger, CSV export, loan obligations, and cooperative balance sheet"),
            ("/savings", "savings", "Savings & CBU", "Deposits, withdrawals, inter-account transfers, and dividend distribution"),
            ("/loans", "loans", "Loans & Co-Makers", "Amortization calculator, loan applications, repayments, and co-maker endorsements"),
            ("/appliances", "appliances", "Appliance Loans", "Finance coop appliances with down payment, installment calculator, and release tracking"),
            ("/store", "store", "Online Store", "Coop Mart member pricing, cart checkout, and staff fulfillment"),
            ("/raffles", "raffles", "Raffle Draws", "Member appreciation draws, live spinning drum, and ticket issuance"),
            ("/approvals", "approvals", "Approvals Queue", "Pending member signups, staff loan reviews, board endorsements, and petty cash"),
            ("/employees", "employees", "Employees & Config", "Configurable loan products, staff & board roles, store inventory, and audit trail"),
            ("/board", "board", "Board of Directors", "Governance resolutions, director quorum voting, and high-value loan approvals"),
            ("/petty-cash", "petty-cash", "Petty Cash", "Custodian fund tracking, voucher lifecycle, liquidation, and replenishments")
        ]
        for (path, view, title, sub) in portalRoutes {
            let comp = "CoopPage_\(view.replacingOccurrences(of: "-", with: "_"))"
            ComponentRegistry.register(ComponentRegistry.Entry(
                name: comp,
                renderer: { _, ctx in
                    let me = try pageMember()
                    Page.title("\(title) — BayaniCoop")
                    let snap = fullCoopState()
                    _ = ctx.state("snap", initial: .object(snap))
                    _ = ctx.state("flash", initial: .string(""))
                    _ = ctx.state("err", initial: .string(""))
                    _ = ctx.state("subTab", initial: .string(""))
                    _ = ctx.state("form", initial: .object([:]))
                    _ = ctx.state("cart", initial: .array([]))
                    _ = ctx.state("spinning", initial: .bool(false))
                    ctx.setProp("view", .string(view))
                    ctx.setProp("title", .string(title))
                    ctx.setProp("subtitle", .string(sub))
                    return renderShellSsr(view: view, title: title, subtitle: sub, member: me, snap: snap, ctx: ctx)
                },
                minifiedJs: portalClientJs,
                isInteractive: true,
                sourceFile: "ui/pages/\(view).lyns"
            ))
            routes.addPage(PageRoute(pattern: path, componentName: comp, layouts: ["CoopLayout"], sourceFile: "ui/pages/\(view).lyns"))
        }
    }

    // MARK: - 1. Global Layout & NotFound

    private static func registerLayout() {
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "CoopLayout",
            renderer: { props, _ in
                Page.title("BayaniCoop — Multi-Purpose Cooperative")
                Page.head("<link rel=\"icon\" type=\"image/svg+xml\" href=\"/favicon.svg\">")
                Page.head("<link rel=\"stylesheet\" href=\"/style.css\">")
                return props["children"]?.stringValue ?? ""
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/layout.lyns"
        ))
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "CoopNotFound",
            renderer: { _, _ in
                Page.title("Not Found — BayaniCoop")
                return "<div class=\"auth-page\"><div class=\"auth-card\"><h1>404 — Page Not Found</h1><p class=\"muted\">No BayaniCoop page exists at <code>\(Html.escape(Page.path()))</code>.</p><a class=\"btn btn-primary\" href=\"/\">Return to Dashboard</a></div></div>"
            },
            minifiedJs: "",
            isInteractive: false,
            sourceFile: "ui/pages/not_found.lyns"
        ))
    }

    // MARK: - 2. Auth Pages (`/login`, `/signup`, `/pending`)

    private static func registerAuthPages() {
        let loginJs = """
        window.__lyn&&window.__lyn.register("CoopLogin",{
          blocks:{
            0:(s)=>{
              const h=__pe.h;
              const demos=[
                ["Elena Santos","Board Chair","elena@coop.local"],
                ["Marco Reyes","Loan Officer","marco@coop.local"],
                ["Carla Mendoza","Regular Member","carla@coop.local"],
                ["Sofia Cruz","Store Clerk & Petty Cash","sofia@coop.local"],
                ["David Lim","Treasurer & Accountant","david@coop.local"],
                ["Ramon Torres","Board Director","ramon@coop.local"]
              ];
              return h("div",{class:"auth-page"},
                h("div",{class:"auth-card"},
                  h("div",{class:"brand",style:{"margin-bottom":"16px"}},
                    h("div",{class:"brand-mark"},"BC"),
                    h("div",null,h("div",{class:"brand-title",style:{color:"var(--text)"}},"BayaniCoop"),h("div",{class:"brand-sub",style:{color:"var(--muted)"}},"Multi-Purpose Cooperative Portal"))
                  ),
                  s.error?h("div",{class:"alert alert-danger"},s.error):null,
                  h("form",{class:"form-grid",onSubmit:async(s,p,e)=>{
                    e.preventDefault();s.busy=true;s.error="";
                    try{const dest=await window.__lyn.callServer("signIn",[s.email,s.password]);window.__lyn.navigate(dest||"/",{reload:true});}
                    catch(err){s.error=err.message||"Sign in failed";}finally{s.busy=false;}
                  }},
                    h("label",{class:"field full"},h("span",null,"Email"),h("input",{type:"email",value:s.email,onInput:(s,p,e)=>{s.email=e.target.value;}})),
                    h("label",{class:"field full"},h("span",null,"Password"),h("input",{type:"password",value:s.password,onInput:(s,p,e)=>{s.password=e.target.value;}})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary",disabled:s.busy,style:{width:"100%"}},s.busy?"Signing in...":"Sign In"))
                  ),
                  h("p",{class:"muted",style:{"margin":"12px 0 8px","font-size":".84rem"}},"Quick-fill demo member (password: coop1234):"),
                  h("div",{class:"demo-grid"},
                    ...demos.map(([nm,rl,em])=>h("button",{type:"button",class:"demo-btn",onClick:async(s,p,_ev)=>{
                      const dest=await window.__lyn.callServer("switchDemo",[em]);
                      window.__lyn.navigate(dest||"/",{reload:true});
                    }},h("span",{class:"demo-name"},nm),h("span",{class:"demo-role"},rl)))
                  ),
                  h("p",{class:"muted",style:{"margin-top":"14px","font-size":".85rem"}},"New member? ",h("a",{href:"/signup"},"Apply for cooperative membership →"))
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "CoopLogin",
            renderer: { _, ctx in
                Page.title("Sign In — BayaniCoop")
                _ = ctx.state("email", initial: .string("elena@coop.local"))
                _ = ctx.state("password", initial: .string("coop1234"))
                _ = ctx.state("error", initial: .string(""))
                _ = ctx.state("busy", initial: .bool(false))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"auth-page\"><div class=\"auth-card\"><h1>BayaniCoop Sign In</h1></div></div>"))</div>"
            },
            minifiedJs: loginJs,
            isInteractive: true,
            sourceFile: "ui/pages/login.lyns"
        ))

        let signupJs = """
        window.__lyn&&window.__lyn.register("CoopSignup",{
          blocks:{
            0:(s)=>{
              const h=__pe.h;
              return h("div",{class:"auth-page"},
                h("div",{class:"auth-card",style:{"max-width":"540px"}},
                  h("div",{class:"brand",style:{"margin-bottom":"14px"}},h("div",{class:"brand-mark"},"BC"),h("div",null,h("div",{class:"brand-title",style:{color:"var(--text)"}},"Membership Application"),h("div",{class:"brand-sub",style:{color:"var(--muted)"}},"Join BayaniCoop Multi-Purpose Cooperative"))),
                  s.error?h("div",{class:"alert alert-danger"},s.error):null,
                  h("form",{class:"form-grid",onSubmit:async(s,p,e)=>{
                    e.preventDefault();s.busy=true;s.error="";
                    try{
                      const dest=await window.__lyn.callServer("signUp",[{name:s.name,email:s.email,phone:s.phone,department:s.department,address:s.address,pledgedShareCapital:Number(s.pledge||5000),password:s.password}]);
                      window.__lyn.navigate(dest||"/pending",{reload:true});
                    }catch(err){s.error=err.message||"Application failed";}finally{s.busy=false;}
                  }},
                    h("label",{class:"field"},h("span",null,"Full Name"),h("input",{value:s.name,onInput:(s,p,e)=>{s.name=e.target.value;}})),
                    h("label",{class:"field"},h("span",null,"Email"),h("input",{type:"email",value:s.email,onInput:(s,p,e)=>{s.email=e.target.value;}})),
                    h("label",{class:"field"},h("span",null,"Phone"),h("input",{value:s.phone,onInput:(s,p,e)=>{s.phone=e.target.value;}})),
                    h("label",{class:"field"},h("span",null,"Department"),h("input",{value:s.department,onInput:(s,p,e)=>{s.department=e.target.value;}})),
                    h("label",{class:"field full"},h("span",null,"Address"),h("input",{value:s.address,onInput:(s,p,e)=>{s.address=e.target.value;}})),
                    h("label",{class:"field"},h("span",null,"Pledged Share Capital (₱)"),h("input",{type:"number",min:"1000",value:s.pledge,onInput:(s,p,e)=>{s.pledge=e.target.value;}})),
                    h("label",{class:"field"},h("span",null,"Password (6+ chars)"),h("input",{type:"password",value:s.password,onInput:(s,p,e)=>{s.password=e.target.value;}})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary",disabled:s.busy,style:{width:"100%"}},s.busy?"Submitting...":"Submit Application"))
                  ),
                  h("p",{class:"muted",style:{"margin-top":"12px","font-size":".85rem"}},"Already a member? ",h("a",{href:"/login"},"Sign in"))
                )
              );
            }
          }
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "CoopSignup",
            renderer: { _, ctx in
                Page.title("Apply for Membership — BayaniCoop")
                _ = ctx.state("name", initial: .string("")); _ = ctx.state("email", initial: .string(""))
                _ = ctx.state("phone", initial: .string("0917-555-0199")); _ = ctx.state("department", initial: .string("Operations"))
                _ = ctx.state("address", initial: .string("Quezon City")); _ = ctx.state("pledge", initial: .string("5000"))
                _ = ctx.state("password", initial: .string("")); _ = ctx.state("error", initial: .string("")); _ = ctx.state("busy", initial: .bool(false))
                return "<div>\(ctx.reactiveBlock(0, "<div class=\"auth-page\"><div class=\"auth-card\"><h1>BayaniCoop Membership Application</h1></div></div>"))</div>"
            },
            minifiedJs: signupJs,
            isInteractive: true,
            sourceFile: "ui/pages/signup.lyns"
        ))

        let pendingJs = """
        window.__lyn&&window.__lyn.register("CoopPending",{
          events:[{el:0,event:"click",fn:async()=>{await window.__lyn.callServer("signOut",[]);window.__lyn.navigate("/login",{reload:true});}}]
        });
        """
        ComponentRegistry.register(ComponentRegistry.Entry(
            name: "CoopPending",
            renderer: { _, ctx in
                guard let m = currentMember() else { try Page.redirect("/login") }
                if m["status"]?.stringValue == "active" { try Page.redirect("/") }
                Page.title("Pending Approval — BayaniCoop")
                ctx.markInteractive()
                return """
                <div class="auth-page"><div class="auth-card">
                  <span class="badge badge-warning">Pending Membership Review</span>
                  <h1 style="margin:10px 0 8px">Welcome, \(Html.escape(m["name"]?.stringValue ?? "Applicant"))</h1>
                  <p class="muted">Member code <code>\(Html.escape(m["memberCode"]?.stringValue ?? ""))</code> is awaiting staff approval in the <a href="/approvals">Approvals Queue</a>. Once approved, your pledged Share Capital (₱\(DemoBootstrap.formatPeso(m["pledgedShareCapital"]?.doubleValue ?? 5000))) will be credited.</p>
                  <div class="row-actions" style="margin-top:16px">
                    <a class="btn btn-primary" href="/pending" data-reload>Refresh Status</a>
                    <button type="button" class="btn" data-pe-e="0">Sign Out</button>
                  </div>
                </div></div>
                """
            },
            minifiedJs: pendingJs,
            isInteractive: true,
            sourceFile: "ui/pages/pending.lyns"
        ))
    }

    // MARK: - 3. Unified Shell + All 11 Signed-In Portals (SSR + Live `lyn.js` Hydration)

    private static func registerPortalPage() {
        // Registered per route inside `registerPages`; shared JS below handles every view cleanly!
    }

    private static func renderShellSsr(view: String, title: String, subtitle: String, member: [String: LynValue], snap: [String: LynValue], ctx: ComponentContext) -> String {
        let cbu = DemoBootstrap.formatPeso(member["shareCapital"]?.doubleValue ?? 0)
        let sav = DemoBootstrap.formatPeso(member["regularSavings"]?.doubleValue ?? 0)
        let pts = member["rewardPoints"]?.intValue ?? 0
        let ssr = """
        <div class="layout">
          <aside class="sidebar">
            <div class="brand"><div class="brand-mark">BC</div><div><div class="brand-title">BayaniCoop</div><div class="brand-sub">Member &amp; Treasury Portal</div></div></div>
            <div class="nav-section-label">Member Services</div>
            <nav class="nav-list">
              <a class="nav-link" href="/">Dashboard</a>
              <a class="nav-link" href="/balances">Balance View</a>
              <a class="nav-link" href="/savings">Savings &amp; CBU</a>
              <a class="nav-link" href="/loans">Loans &amp; Co-Makers</a>
              <a class="nav-link" href="/appliances">Appliance Loans</a>
              <a class="nav-link" href="/store">Online Store</a>
              <a class="nav-link" href="/raffles">Raffle Draws</a>
            </nav>
            <div class="nav-section-label">Operations &amp; Governance</div>
            <nav class="nav-list">
              <a class="nav-link" href="/approvals">Approvals Queue</a>
              <a class="nav-link" href="/employees">Employees &amp; Config</a>
              <a class="nav-link" href="/board">Board of Directors</a>
              <a class="nav-link" href="/petty-cash">Petty Cash</a>
            </nav>
          </aside>
          <div class="main-col">
            <header class="topbar">
              <div><h1>\(Html.escape(title))</h1><div class="topbar-sub">\(Html.escape(subtitle))</div></div>
              <div class="topbar-actions">
                <span class="badge badge-primary">CBU: ₱\(cbu)</span>
                <span class="badge badge-success">Savings: ₱\(sav)</span>
                <span class="badge badge-info">Pts: \(pts)</span>
              </div>
            </header>
            <main class="content"><div class="card"><h2>\(Html.escape(title))</h2></div></main>
          </div>
        </div>
        """
        return "<div>\(ctx.reactiveBlock(0, ssr))</div>"
    }

    /// Full interactive client renderer for all 11 BayaniCoop portals, bound to real `lyn.js` VDOM & RPCs!
    private static let portalClientJs: String = {
        let views = ["dashboard", "balances", "savings", "loans", "appliances", "store", "raffles", "approvals", "employees", "board", "petty_cash"]
        let coreFn = """
        const __coopRender=(s,p)=>{
          const h=__pe.h;
          const snap=s.snap||{};
          const me=snap.member||{};
          const badges=snap.badges||{};
          const members=snap.members||[];
          const activeMembers=members.filter(x=>x.status==="active");
          const cfgs=snap.loanConfigs||[];
          const loans=snap.loans||[];
          const cms=snap.coMakerRequests||[];
          const prods=snap.storeProducts||[];
          const orders=snap.storeOrders||[];
          const pc=snap.pettyCash||{vouchers:[],replenishments:[],fundLimit:25000,balance:0,lowThreshold:5000};
          const resolutions=snap.boardResolutions||[];
          const raffles=snap.raffles||[];
          const txns=snap.savingsTxns||[];
          const audits=snap.auditLogs||[];
          const bs=snap.balanceSheet||{};
          const isStaff=!!(me.isEmployee||me.isDirector);
          const isDir=!!me.isDirector;
          const path=location.pathname;
          const fmt=(n)=>{const v=Math.round((Number(n)||0)*1000)/1000;return v.toLocaleString("en-US",{minimumFractionDigits:0,maximumFractionDigits:3});};
          const peso=(n)=>"₱"+fmt(n);
          const f=(k,def)=>{const o=s.form||{};return o[k]!==undefined?o[k]:def;};
          const setF=(s,k,v)=>{s.form=Object.assign({},s.form||{},{[k]:v});};
          const run=async(s,fn,args,okMsg)=>{
            s.err="";s.flash="";
            try{s.snap=await window.__lyn.callServer(fn,args);if(okMsg) s.flash=okMsg;}
            catch(e){s.err=e.message||"Action failed";}
          };
          const statusBadge=(st)=>{
            const v=String(st||"");
            const cls=(v==="active"||v==="approved"||v==="completed"||v==="passed"||v==="paid"||v==="liquidated"||v==="delivered"||v==="accepted")?"badge-success":
                      (v==="rejected"||v==="declined"||v==="cancelled")?"badge-danger":
                      (v==="pending"||v==="pending_board"||v==="pending_staff"||v==="awaiting_comakers"||v==="requested"||v==="open")?"badge-warning":"badge-info";
            return h("span",{class:"badge "+cls},v.replace(/_/g," "));
          };

          const view=p.view||"dashboard";
          let body=null;

          if(view==="dashboard"){
            const myLoans=loans.filter(l=>Number(l.memberId)===Number(me.id)&&l.status==="active");
            const myDebt=myLoans.reduce((a,l)=>a+(Number(l.remainingBalance)||0),0);
            const myPendingCm=cms.filter(c=>Number(c.coMakerId)===Number(me.id)&&c.status==="pending");
            const myTxns=txns.filter(t=>Number(t.memberId)===Number(me.id)).slice(0,6);
            const openRes=resolutions.filter(r=>r.status==="open");
            const demos=[["Elena Santos","Board Chair","elena@coop.local"],["Marco Reyes","Loan Officer","marco@coop.local"],["Carla Mendoza","Regular Member","carla@coop.local"],["Sofia Cruz","Store Clerk","sofia@coop.local"],["David Lim","Treasurer","david@coop.local"],["Ramon Torres","Director","ramon@coop.local"]];
            body=__pe.frag(
              h("div",{class:"grid grid-4"},
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Share Capital (CBU)"),h("div",{class:"stat-value"},peso(me.shareCapital)),h("div",{class:"stat-note"},"Required collateral for loans")),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Regular Savings"),h("div",{class:"stat-value"},peso(me.regularSavings)),h("div",{class:"stat-note"},"Available for Coop Mart & repayments")),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Time Deposit"),h("div",{class:"stat-value"},peso(me.timeDeposit)),h("div",{class:"stat-note"},"Reward Points: "+String(me.rewardPoints||0))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Active Loan Balance"),h("div",{class:"stat-value"},peso(myDebt)),h("div",{class:"stat-note"},String(myLoans.length)+" active loan(s)"))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},h("div",null,h("h2",{class:"card-title"},"Demo Persona Switcher"),h("div",{class:"card-sub"},"Switch instantly between Member, Loan Officer, Store Clerk, Treasurer, and Board Chair"))),
                h("div",{class:"demo-grid"},...demos.map(([nm,rl,em])=>h("button",{type:"button",class:"demo-btn",style:{borderColor:me.email===em?"var(--primary)":undefined},onClick:async(s,p,_ev)=>{await window.__lyn.callServer("switchDemo",[em]);window.__lyn.navigate(location.pathname,{reload:true});}},h("span",{class:"demo-name"},nm),h("span",{class:"demo-role"},rl))))
              ),
              myPendingCm.length>0?h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},h("h2",{class:"card-title"},"Pending Co-Maker Requests ("+myPendingCm.length+")")),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan"),h("th",null,"Borrower"),h("th",{class:"num"},"Guaranteed"),h("th",null,"Action"))),
                  h("tbody",null,...myPendingCm.map(c=>h("tr",null,h("td",{class:"mono"},c.loanNumber),h("td",null,c.borrowerName),h("td",{class:"num"},peso(c.guaranteedAmount)),h("td",{class:"row-actions"},
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"loansCoMakerDecision",[Number(c.id),"accept","Endorsed from dashboard"],"Accepted co-maker request")},"Accept"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"loansCoMakerDecision",[Number(c.id),"decline","Declined"],"Declined co-maker request")},"Decline")
                  ))))
                ))
              ):null,
              h("div",{class:"grid grid-2",style:{"margin-top":"16px"}},
                h("div",{class:"card"},
                  h("div",{class:"card-header"},h("h2",{class:"card-title"},"Recent Account Transactions"),h("a",{class:"btn btn-sm",href:"/balances"},"Full Ledger →")),
                  h("div",{class:"table-wrap"},h("table",null,
                    h("thead",null,h("tr",null,h("th",null,"Ref"),h("th",null,"Type"),h("th",{class:"num"},"Amount"),h("th",{class:"num"},"Balance"))),
                    h("tbody",null,...myTxns.map(t=>h("tr",null,h("td",{class:"mono"},t.reference),h("td",null,t.txnType),h("td",{class:"num"},peso(t.amount)),h("td",{class:"num"},peso(t.balanceAfter)))))
                  ))
                ),
                h("div",{class:"card"},
                  h("div",{class:"card-header"},h("h2",{class:"card-title"},"Open Board Resolutions ("+openRes.length+")"),h("a",{class:"btn btn-sm",href:"/board"},"Board →")),
                  h("div",{class:"table-wrap"},h("table",null,
                    h("thead",null,h("tr",null,h("th",null,"Code"),h("th",null,"Title"),h("th",null,"Votes"))),
                    h("tbody",null,...openRes.map(r=>h("tr",null,h("td",{class:"mono"},r.code),h("td",null,r.title),h("td",null,String((r.votes||[]).length)+" vote(s)"))))
                  ))
                )
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},h("h2",{class:"card-title"},"Cooperative Activity Feed")),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Actor"),h("th",null,"Action"),h("th",null,"Target"),h("th",null,"Details"))),
                  h("tbody",null,...audits.slice(0,8).map(a=>h("tr",null,h("td",null,a.actorName),h("td",null,h("span",{class:"badge badge-info"},a.action)),h("td",{class:"mono"},a.target),h("td",null,a.note||""))))
                ))
              )
            );
          } else if(view==="balances"){
            const acctF=f("acct","all");const sq=String(f("q","")).toLowerCase();
            const myTxns=txns.filter(t=>Number(t.memberId)===Number(me.id)&&(acctF==="all"||t.accountType===acctF)&&(!sq||(String(t.reference||"")+" "+String(t.note||"")+" "+String(t.txnType||"")).toLowerCase().includes(sq)));
            const myLoans=loans.filter(l=>Number(l.memberId)===Number(me.id));
            body=__pe.frag(
              h("div",{class:"grid grid-3"},
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Share Capital (CBU)"),h("div",{class:"stat-value"},peso(me.shareCapital))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Regular Savings"),h("div",{class:"stat-value"},peso(me.regularSavings))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Time Deposit"),h("div",{class:"stat-value"},peso(me.timeDeposit)))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},
                  h("h2",{class:"card-title"},"Personal Statement & Ledger"),
                  h("div",{class:"row-actions"},
                    h("select",{value:acctF,onChange:(s,p,e)=>setF(s,"acct",e.target.value)},h("option",{value:"all"},"All Accounts"),h("option",{value:"share_capital"},"Share Capital"),h("option",{value:"regular_savings"},"Regular Savings"),h("option",{value:"time_deposit"},"Time Deposit")),
                    h("input",{placeholder:"Search ref/note...",value:f("q",""),onInput:(s,p,e)=>setF(s,"q",e.target.value)}),
                    h("a",{class:"btn btn-primary btn-sm",href:"/export/ledger.csv","data-reload":""},"⤓ Export CSV")
                  )
                ),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Date"),h("th",null,"Ref"),h("th",null,"Account"),h("th",null,"Type"),h("th",{class:"num"},"Amount"),h("th",{class:"num"},"Balance"),h("th",null,"Note"))),
                  h("tbody",null,...myTxns.map(t=>h("tr",null,h("td",{class:"mono"},String(t.createdAt||"").slice(0,10)),h("td",{class:"mono"},t.reference),h("td",null,t.accountType),h("td",null,t.txnType),h("td",{class:"num"},peso(t.amount)),h("td",{class:"num"},peso(t.balanceAfter)),h("td",null,t.note))))
                ))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},h("h2",{class:"card-title"},"My Loan Obligations")),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan #"),h("th",null,"Product"),h("th",{class:"num"},"Principal"),h("th",{class:"num"},"Remaining"),h("th",null,"Status"))),
                  h("tbody",null,...myLoans.map(l=>h("tr",null,h("td",{class:"mono"},l.loanNumber),h("td",null,l.configName),h("td",{class:"num"},peso(l.principal)),h("td",{class:"num"},peso(l.remainingBalance)),h("td",null,statusBadge(l.status)))))
                ))
              ),
              isStaff?h("div",{class:"card",style:{"margin-top":"16px"}},
                h("div",{class:"card-header"},h("h2",{class:"card-title"},"Cooperative Balance Sheet (Treasury & Governance View)")),
                h("div",{class:"grid grid-3"},
                  h("div",null,h("h3",null,"Assets"),h("p",null,"Cash on Hand: ",h("strong",null,peso(bs.cashOnHand))),h("p",null,"Petty Cash: ",h("strong",null,peso(bs.pettyCashBalance))),h("p",null,"Loans Receivable: ",h("strong",null,peso(bs.loansReceivable))),h("p",null,"Total Assets: ",h("strong",null,peso(bs.totalAssets)))),
                  h("div",null,h("h3",null,"Member Equity & Liabilities"),h("p",null,"Share Capital (CBU): ",h("strong",null,peso(bs.shareCapital))),h("p",null,"Regular Savings: ",h("strong",null,peso(bs.regularSavings))),h("p",null,"Time Deposits: ",h("strong",null,peso(bs.timeDeposits))),h("p",null,"Total Member Equity: ",h("strong",null,peso(bs.totalMemberEquity)))),
                  h("div",null,h("h3",null,"Income & Distributions"),h("p",null,"Interest Earned: ",h("strong",null,peso(bs.interestEarned))),h("p",null,"Fees Earned: ",h("strong",null,peso(bs.feesEarned))),h("p",null,"Store Revenue: ",h("strong",null,peso(bs.storeRevenue))),h("p",null,"Dividends Paid: ",h("strong",null,peso(bs.dividendsPaid))))
                )
              ):null
            );
          } else if(view==="savings"){
            const tab=s.subTab||"deposit";
            body=__pe.frag(
              h("div",{class:"tabs"},
                ...[["deposit","Deposit"],["withdraw","Withdraw"],["transfer","Transfer"],...(isStaff?[["dividends","Post Interest & Dividends"]]:[])].map(([k,lbl])=>h("button",{type:"button",class:"tab-btn"+(tab===k?" active":""),onClick:(s,p,_ev)=>{s.subTab=k;}},lbl))
              ),
              tab==="deposit"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Deposit to Account"),
                h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"savingsDeposit",[Number(f("depMem",me.id)),f("depAcct","regular_savings"),Number(f("depAmt",2500)),f("depNote","Member deposit")],"Deposit posted!");}},
                  isStaff?h("label",{class:"field"},h("span",null,"Target Member (Teller)"),h("select",{value:String(f("depMem",me.id)),onChange:(s,p,e)=>setF(s,"depMem",e.target.value)},...activeMembers.map(m=>h("option",{value:String(m.id)},m.name+" ("+m.memberCode+")")))):null,
                  h("label",{class:"field"},h("span",null,"Account"),h("select",{value:f("depAcct","regular_savings"),onChange:(s,p,e)=>setF(s,"depAcct",e.target.value)},h("option",{value:"regular_savings"},"Regular Savings"),h("option",{value:"share_capital"},"Share Capital (CBU)"),h("option",{value:"time_deposit"},"Time Deposit"))),
                  h("label",{class:"field"},h("span",null,"Amount (₱)"),h("input",{type:"number",min:"1",value:String(f("depAmt",2500)),onInput:(s,p,e)=>setF(s,"depAmt",e.target.value)})),
                  h("label",{class:"field"},h("span",null,"Note"),h("input",{value:f("depNote",""),placeholder:"Payroll contribution",onInput:(s,p,e)=>setF(s,"depNote",e.target.value)})),
                  h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"Post Deposit"))
                )
              ):tab==="withdraw"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Withdraw from Own Account"),
                h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"savingsWithdraw",[f("wAcct","regular_savings"),Number(f("wAmt",1000)),f("wNote","Withdrawal")],"Withdrawal completed!");}},
                  h("label",{class:"field"},h("span",null,"Account"),h("select",{value:f("wAcct","regular_savings"),onChange:(s,p,e)=>setF(s,"wAcct",e.target.value)},h("option",{value:"regular_savings"},"Regular Savings ("+peso(me.regularSavings)+")"),h("option",{value:"share_capital"},"Share Capital ("+peso(me.shareCapital)+", min ₱1,000)"),h("option",{value:"time_deposit"},"Time Deposit ("+peso(me.timeDeposit)+")"))),
                  h("label",{class:"field"},h("span",null,"Amount (₱)"),h("input",{type:"number",min:"1",value:String(f("wAmt",1000)),onInput:(s,p,e)=>setF(s,"wAmt",e.target.value)})),
                  h("label",{class:"field full"},h("span",null,"Note"),h("input",{value:f("wNote",""),onInput:(s,p,e)=>setF(s,"wNote",e.target.value)})),
                  h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"Confirm Withdrawal"))
                )
              ):tab==="transfer"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Inter-Account Transfer"),
                h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"savingsTransfer",[f("tFrom","regular_savings"),f("tTo","share_capital"),Number(f("tAmt",1000))],"Transfer completed!");}},
                  h("label",{class:"field"},h("span",null,"From Account"),h("select",{value:f("tFrom","regular_savings"),onChange:(s,p,e)=>setF(s,"tFrom",e.target.value)},h("option",{value:"regular_savings"},"Regular Savings"),h("option",{value:"share_capital"},"Share Capital"),h("option",{value:"time_deposit"},"Time Deposit"))),
                  h("label",{class:"field"},h("span",null,"To Account"),h("select",{value:f("tTo","share_capital"),onChange:(s,p,e)=>setF(s,"tTo",e.target.value)},h("option",{value:"share_capital"},"Share Capital"),h("option",{value:"regular_savings"},"Regular Savings"),h("option",{value:"time_deposit"},"Time Deposit"))),
                  h("label",{class:"field"},h("span",null,"Amount (₱)"),h("input",{type:"number",min:"1",value:String(f("tAmt",1000)),onInput:(s,p,e)=>setF(s,"tAmt",e.target.value)})),
                  h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"Transfer Funds"))
                )
              ):h("div",{class:"card"},
                h("h2",{class:"card-title"},"Distribute Interest & Share Capital Dividends"),
                h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"savingsPostDividends",[Number(f("savPct",2.0)),Number(f("cbuPct",4.5))],"Posted interest & dividends to all active members!");}},
                  h("label",{class:"field"},h("span",null,"Savings Interest (%)"),h("input",{type:"number",step:"0.1",value:String(f("savPct",2.0)),onInput:(s,p,e)=>setF(s,"savPct",e.target.value)})),
                  h("label",{class:"field"},h("span",null,"CBU Dividend (%)"),h("input",{type:"number",step:"0.1",value:String(f("cbuPct",4.5)),onInput:(s,p,e)=>setF(s,"cbuPct",e.target.value)})),
                  h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-accent"},"Post Dividends to All Active Members"))
                )
              )
            );
          } else if(view==="loans"){
            const tab=s.subTab||"apply";
            const nonAppCfgs=cfgs.filter(c=>!c.isAppliance);
            const selCfgId=Number(f("lCfg",(nonAppCfgs[0]&&nonAppCfgs[0].id)||1));
            const selCfg=cfgs.find(c=>Number(c.id)===selCfgId)||nonAppCfgs[0]||{annualRate:12,processingFeePct:2,interestMethod:"diminishing",requiredCoMakers:1,minAmount:5000,maxAmount:100000};
            const prin=Number(f("lPrin",20000));const term=Number(f("lTerm",12));
            const fee=Math.round(prin*(Number(selCfg.processingFeePct||2)/100)*100)/100;
            const r=(Number(selCfg.annualRate||12)/100)/12;
            const monthly=selCfg.interestMethod==="flat"?Math.round((prin+prin*(Number(selCfg.annualRate||12)/100)*(term/12))/term*100)/100:Math.round((prin*r*Math.pow(1+r,term)/(Math.pow(1+r,term)-1))*100)/100;
            const myLoans=loans.filter(l=>Number(l.memberId)===Number(me.id));
            const myCms=cms.filter(c=>Number(c.coMakerId)===Number(me.id));
            const peers=activeMembers.filter(m=>Number(m.id)!==Number(me.id));
            body=__pe.frag(
              h("div",{class:"tabs"},
                h("button",{type:"button",class:"tab-btn"+(tab==="apply"?" active":""),onClick:(s,p,_ev)=>{s.subTab="apply";}},"Apply & Loan Calculator"),
                h("button",{type:"button",class:"tab-btn"+(tab==="myloans"?" active":""),onClick:(s,p,_ev)=>{s.subTab="myloans";}},"My Loans ("+myLoans.length+")"),
                h("button",{type:"button",class:"tab-btn"+(tab==="comakers"?" active":""),onClick:(s,p,_ev)=>{s.subTab="comakers";}},"Co-Maker Requests ("+myCms.filter(x=>x.status==="pending").length+")")
              ),
              tab==="apply"?h("div",{class:"grid grid-2"},
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"New Loan Application"),
                  h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{
                    e.preventDefault();
                    const cm1=Number(f("cm1",(peers[0]&&peers[0].id)||0));
                    const cm2=Number(f("cm2",(peers[1]&&peers[1].id)||0));
                    const chosen=[cm1,...(Number(selCfg.requiredCoMakers)>1&&cm2&&cm2!==cm1?[cm2]:[])].filter(Boolean);
                    run(s,"loansApply",[selCfgId,prin,term,f("lPurp","Personal loan"),chosen],"Submitted loan application!");
                  }},
                    h("label",{class:"field full"},h("span",null,"Loan Product"),h("select",{value:String(selCfgId),onChange:(s,p,e)=>setF(s,"lCfg",e.target.value)},...nonAppCfgs.map(c=>h("option",{value:String(c.id)},c.code+" — "+c.name+" ("+c.annualRate+"% "+c.interestMethod+")")))),
                    h("label",{class:"field"},h("span",null,"Principal (₱)"),h("input",{type:"number",value:String(prin),onInput:(s,p,e)=>setF(s,"lPrin",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Term (months)"),h("input",{type:"number",value:String(term),onInput:(s,p,e)=>setF(s,"lTerm",e.target.value)})),
                    h("label",{class:"field full"},h("span",null,"Purpose"),h("input",{value:f("lPurp",""),placeholder:"Home improvement / education",onInput:(s,p,e)=>setF(s,"lPurp",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Co-Maker #1"),h("select",{value:String(f("cm1",(peers[0]&&peers[0].id)||0)),onChange:(s,p,e)=>setF(s,"cm1",e.target.value)},...peers.map(m=>h("option",{value:String(m.id)},m.name)))),
                    Number(selCfg.requiredCoMakers)>1?h("label",{class:"field"},h("span",null,"Co-Maker #2"),h("select",{value:String(f("cm2",(peers[1]&&peers[1].id)||0)),onChange:(s,p,e)=>setF(s,"cm2",e.target.value)},...peers.map(m=>h("option",{value:String(m.id)},m.name)))):null,
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"Submit Loan Application"))
                  )
                ),
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Live Amortization Estimate"),
                  h("p",null,"Product: ",h("strong",null,selCfg.name)),
                  h("p",null,"Estimated Monthly Payment: ",h("strong",null,peso(monthly))),
                  h("p",null,"Processing Fee ("+selCfg.processingFeePct+"%): ",h("strong",null,peso(fee))),
                  h("p",null,"Net Proceeds: ",h("strong",null,peso(Math.max(0,prin-fee)))),
                  h("p",{class:"muted"},"Min Share Capital Required: "+peso(prin*(selCfg.minShareCapitalRatio||0.1))+" · Co-makers needed: "+String(selCfg.requiredCoMakers||1))
                )
              ):tab==="myloans"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"My Loans & Repayment Schedules"),
                myLoans.length===0?h("div",{class:"empty-state"},"No loans yet."):
                myLoans.map(l=>h("div",{class:"card",style:{"margin-top":"12px"}},
                  h("div",{class:"card-header"},
                    h("div",null,h("strong",{class:"mono"},l.loanNumber)," · ",l.configName," ",statusBadge(l.status)),
                    l.status==="active"?h("div",{class:"row-actions"},
                      h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"loansRepay",[Number(l.id),"savings"],"Paid next installment from savings (+15 pts)!")},"Pay Installment (Savings)"),
                      h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>run(s,"loansRepay",[Number(l.id),"cash"],"Paid next installment in cash (+15 pts)!")},"Pay (Cash)")
                    ):null
                  ),
                  h("p",null,"Principal: ",h("strong",null,peso(l.principal))," · Monthly: ",h("strong",null,peso(l.monthlyPayment))," · Remaining: ",h("strong",null,peso(l.remainingBalance))),
                  (l.schedule&&l.schedule.length>0)?h("div",{class:"table-wrap"},h("table",null,
                    h("thead",null,h("tr",null,h("th",null,"#"),h("th",null,"Due Date"),h("th",{class:"num"},"Principal"),h("th",{class:"num"},"Interest"),h("th",{class:"num"},"Total"),h("th",null,"Status"))),
                    h("tbody",null,...l.schedule.map(r=>h("tr",null,h("td",null,String(r.installment)),h("td",{class:"mono"},r.dueDate),h("td",{class:"num"},peso(r.principal)),h("td",{class:"num"},peso(r.interest)),h("td",{class:"num"},peso(r.total)),h("td",null,r.paid?h("span",{class:"badge badge-success"},"Paid "+String(r.paidAt||"")):h("span",{class:"badge badge-warning"},"Due")))))
                  )):null
                ))
              ):h("div",{class:"card"},
                h("h2",{class:"card-title"},"Co-Maker Requests for You"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan"),h("th",null,"Borrower"),h("th",{class:"num"},"Guaranteed"),h("th",null,"Status"),h("th",null,"Actions"))),
                  h("tbody",null,...myCms.map(c=>h("tr",null,h("td",{class:"mono"},c.loanNumber),h("td",null,c.borrowerName),h("td",{class:"num"},peso(c.guaranteedAmount)),h("td",null,statusBadge(c.status)),h("td",{class:"row-actions"},c.status==="pending"?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"loansCoMakerDecision",[Number(c.id),"accept","Endorsed"],"Accepted co-maker endorsement!")},"Accept"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"loansCoMakerDecision",[Number(c.id),"decline","Declined"],"Declined request")},"Decline")
                  ):h("span",{class:"muted"},c.note||"—")))))
                ))
              )
            );
          } else if(view==="appliances"){
            const appProds=prods.filter(x=>x.applianceEligible);
            const appLoans=loans.filter(l=>l.isAppliance);
            const selPid=Number(f("appProd",(appProds[0]&&appProds[0].id)||1));
            const selProd=appProds.find(x=>Number(x.id)===selPid)||appProds[0]||{memberPrice:22490,name:"Appliance"};
            const dp=Number(f("appDp",2490));const term=Number(f("appTerm",12));
            const peers=activeMembers.filter(m=>Number(m.id)!==Number(me.id));
            body=__pe.frag(
              h("div",{class:"grid grid-2"},
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Appliance & Gadget Financing"),
                  h("form",{class:"form-grid",style:{"margin-top":"12px"},onSubmit:(s,p,e)=>{
                    e.preventDefault();
                    run(s,"submitApplianceLoan",[selPid,term,dp,[Number(f("appCm",(peers[0]&&peers[0].id)||0))]],"Appliance loan application submitted!");
                  }},
                    h("label",{class:"field full"},h("span",null,"Select Eligible Appliance"),h("select",{value:String(selPid),onChange:(s,p,e)=>setF(s,"appProd",e.target.value)},...appProds.map(x=>h("option",{value:String(x.id)},x.name+" — "+peso(x.memberPrice)+" ("+x.stock+" in stock)")))),
                    h("label",{class:"field"},h("span",null,"Down Payment (₱)"),h("input",{type:"number",min:"0",value:String(dp),onInput:(s,p,e)=>setF(s,"appDp",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Term (6–24 mos)"),h("input",{type:"number",min:"6",max:"24",value:String(term),onInput:(s,p,e)=>setF(s,"appTerm",e.target.value)})),
                    h("label",{class:"field full"},h("span",null,"Co-Maker"),h("select",{value:String(f("appCm",(peers[0]&&peers[0].id)||0)),onChange:(s,p,e)=>setF(s,"appCm",e.target.value)},...peers.map(m=>h("option",{value:String(m.id)},m.name)))),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"Apply for Appliance Loan"))
                  )
                ),
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Financing Breakdown"),
                  h("p",null,"Item: ",h("strong",null,selProd.name)),
                  h("p",null,"Member Price: ",h("strong",null,peso(selProd.memberPrice))),
                  h("p",null,"Financed Principal: ",h("strong",null,peso(Math.max(0,(selProd.memberPrice||0)-dp)))),
                  h("p",null,"Est. Monthly (10% flat): ",h("strong",null,peso(Math.round((Math.max(0,(selProd.memberPrice||0)-dp)*(1+0.10*(term/12)))/Math.max(1,term)*100)/100)))
                )
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"Appliance Loans & Delivery Tracking"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan #"),h("th",null,"Member"),h("th",null,"Appliance"),h("th",{class:"num"},"Principal"),h("th",null,"Loan Status"),h("th",null,"Delivery"),h("th",null,"Action"))),
                  h("tbody",null,...appLoans.map(l=>h("tr",null,h("td",{class:"mono"},l.loanNumber),h("td",null,l.memberName),h("td",null,l.productName||l.purpose),h("td",{class:"num"},peso(l.principal)),h("td",null,statusBadge(l.status)),h("td",null,statusBadge(l.deliveryStatus||"pending")),h("td",null,(isStaff&&l.deliveryStatus==="approved_for_release")?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitApplianceDelivery",[Number(l.id)],"Marked appliance delivered!")},"Mark Delivered"):"—"))))
                ))
              )
            );
          } else if(view==="store"){
            const tab=s.subTab||"catalog";
            const catF=f("cat","All");const sq=String(f("sq","")).toLowerCase();
            const cats=["All",...Array.from(new Set(prods.map(x=>x.category)))];
            const filtered=prods.filter(x=>(catF==="All"||x.category===catF)&&(!sq||(x.name+" "+x.sku).toLowerCase().includes(sq)));
            const cart=s.cart||[];
            const addToCart=(s,pr)=>{
              const next=cart.map(x=>Object.assign({},x));
              const ex=next.find(x=>Number(x.productId)===Number(pr.id));
              if(ex) ex.qty+=1; else next.push({productId:pr.id,name:pr.name,unitPrice:pr.memberPrice,qty:1});
              s.cart=next;
            };
            const cartTotal=cart.reduce((a,x)=>a+x.unitPrice*x.qty,0);
            const myOrders=orders.filter(o=>Number(o.memberId)===Number(me.id));
            body=__pe.frag(
              h("div",{class:"tabs"},
                h("button",{type:"button",class:"tab-btn"+(tab==="catalog"?" active":""),onClick:(s,p,_ev)=>{s.subTab="catalog";}},"Catalog & Cart ("+cart.reduce((a,x)=>a+x.qty,0)+")"),
                h("button",{type:"button",class:"tab-btn"+(tab==="orders"?" active":""),onClick:(s,p,_ev)=>{s.subTab="orders";}},"My Orders ("+myOrders.length+")"),
                isStaff?h("button",{type:"button",class:"tab-btn"+(tab==="fulfill"?" active":""),onClick:(s,p,_ev)=>{s.subTab="fulfill";}},"Staff Fulfillment ("+orders.length+")"):null
              ),
              tab==="catalog"?h("div",{class:"grid grid-3"},
                h("div",{style:{"grid-column":"span 2"}},
                  h("div",{class:"row-actions",style:{"margin-bottom":"12px"}},
                    ...cats.map(c=>h("button",{type:"button",class:"btn btn-sm"+(catF===c?" btn-primary":""),onClick:(s,p,_ev)=>setF(s,"cat",c)},c)),
                    h("input",{placeholder:"Search products...",value:f("sq",""),onInput:(s,p,e)=>setF(s,"sq",e.target.value)})
                  ),
                  h("div",{class:"grid grid-2"},...filtered.map(pr=>h("div",{class:"card"},
                    h("span",{class:"badge badge-info"},pr.category),
                    h("h3",{style:{margin:"8px 0 4px"}},pr.name),
                    h("div",{class:"muted mono",style:{"font-size":".8rem"}},pr.sku+" · Stock: "+pr.stock),
                    h("p",null,h("strong",null,peso(pr.memberPrice))," ",h("span",{class:"muted",style:{"text-decoration":"line-through","font-size":".82rem"}},peso(pr.retailPrice))),
                    h("button",{type:"button",class:"btn btn-primary btn-sm",disabled:pr.stock<=0,onClick:(s,p,_ev)=>addToCart(s,pr)},pr.stock>0?"+ Add to Cart":"Out of Stock")
                  )))
                ),
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Cart Checkout"),
                  cart.length===0?h("p",{class:"muted"},"Your cart is empty."):__pe.frag(
                    ...cart.map((it,idx)=>h("div",{class:"row-actions",style:{"justify-content":"space-between","margin":"6px 0"}},
                      h("span",null,it.name+" × "+it.qty),
                      h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>{s.cart=cart.filter((_,i)=>i!==idx);}},"×")
                    )),
                    h("p",{style:{"margin-top":"10px"}},"Total: ",h("strong",null,peso(cartTotal))),
                    h("label",{class:"field"},h("span",null,"Payment"),h("select",{value:f("pay","savings_deduct"),onChange:(s,p,e)=>setF(s,"pay",e.target.value)},h("option",{value:"savings_deduct"},"Deduct from Regular Savings"),h("option",{value:"cash_pickup"},"Cash on Pickup"))),
                    h("label",{class:"field",style:{"margin-top":"8px"}},h("span",null,"Fulfillment"),h("select",{value:f("deliv","pickup"),onChange:(s,p,e)=>setF(s,"deliv",e.target.value)},h("option",{value:"pickup"},"Branch Pickup"),h("option",{value:"delivery"},"Delivery"))),
                    h("button",{type:"button",class:"btn btn-primary",style:{width:"100%","margin-top":"12px"},onClick:async(s,p,_ev)=>{await run(s,"submitStoreOrder",[cart,f("pay","savings_deduct"),f("deliv","pickup"),[]],"Order placed!");if(!s.err) s.cart=[];}},"Place Order")
                  )
                )
              ):tab==="orders"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"My Coop Mart Orders"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Order #"),h("th",{class:"num"},"Total"),h("th",null,"Payment"),h("th",null,"Status"))),
                  h("tbody",null,...myOrders.map(o=>h("tr",null,h("td",{class:"mono"},o.orderNumber),h("td",{class:"num"},peso(o.totalAmount)),h("td",null,o.paymentMethod),h("td",null,statusBadge(o.status)))))
                ))
              ):h("div",{class:"card"},
                h("h2",{class:"card-title"},"Staff Order Fulfillment"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Order #"),h("th",null,"Member"),h("th",{class:"num"},"Total"),h("th",null,"Status"),h("th",null,"Action"))),
                  h("tbody",null,...orders.map(o=>h("tr",null,h("td",{class:"mono"},o.orderNumber),h("td",null,o.memberName),h("td",{class:"num"},peso(o.totalAmount)),h("td",null,statusBadge(o.status)),h("td",{class:"row-actions"},
                    o.status==="pending_fulfillment"?h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>run(s,"submitStoreOrderStatus",[Number(o.id),"ready_for_release"],"Marked ready for release")},"Ready"):null,
                    o.status!=="completed"&&o.status!=="cancelled"?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitStoreOrderStatus",[Number(o.id),"completed"],"Order completed!")},"Complete"):null
                  ))))
                ))
              )
            );
          } else if(view==="raffles"){
            const selId=Number(s.subTab||(raffles[0]&&raffles[0].id)||1);
            const rf=raffles.find(x=>Number(x.id)===selId)||raffles[0]||{prizes:[],tickets:[]};
            body=__pe.frag(
              h("div",{class:"tabs"},...raffles.map(x=>h("button",{type:"button",class:"tab-btn"+(Number(x.id)===Number(rf.id)?" active":""),onClick:(s,p,_ev)=>{s.subTab=String(x.id);}},x.title+" ("+x.status+")"))),
              h("div",{class:"card"},
                h("div",{class:"card-header"},h("div",null,h("h2",{class:"card-title"},rf.title),h("div",{class:"card-sub"},"Draw Date: "+rf.drawDate+" · "+(rf.tickets||[]).length+" tickets in drum")),statusBadge(rf.status)),
                s.spinning?h("div",{class:"alert alert-info"},"🎰 Spinning ticket drum..."):null,
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Tier"),h("th",null,"Prize"),h("th",null,"Winner"),h("th",null,"Ticket"),h("th",null,"Draw"))),
                  h("tbody",null,...(rf.prizes||[]).map((pr,idx)=>h("tr",null,
                    h("td",null,h("strong",null,pr.tier)),h("td",null,pr.name),h("td",null,pr.winnerName||"—"),h("td",{class:"mono"},pr.winningTicket||"—"),
                    h("td",null,(isStaff&&!pr.winnerId)?h("button",{type:"button",class:"btn btn-accent btn-sm",disabled:s.spinning,onClick:(s,p,_ev)=>{
                      s.spinning=true;setTimeout(async()=>{s.spinning=false;await run(s,"submitRaffleDraw",[Number(rf.id),idx],"Winner drawn!");},650);
                    }},"Draw Winner"):(pr.winnerId?h("span",{class:"badge badge-success"},"Drawn"):"Pending"))
                  )))
                ))
              ),
              isStaff?h("div",{class:"grid grid-2",style:{"margin-top":"16px"}},
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Issue Tickets"),
                  h("div",{class:"row-actions",style:{margin:"10px 0"}},h("button",{type:"button",class:"btn btn-accent btn-sm",onClick:(s,p,_ev)=>run(s,"submitRaffleBulkTickets",[Number(rf.id),10000],"Issued bulk savings tickets!")},"Bulk Issue (1 per ₱10,000)")),
                  h("form",{class:"form-grid",onSubmit:(s,p,e)=>{e.preventDefault();run(s,"submitRaffleTickets",[Number(rf.id),Number(f("rtMem",(activeMembers[0]&&activeMembers[0].id)||1)),Number(f("rtCnt",1)),f("rtRes","Member bonus")],"Tickets issued!");}},
                    h("label",{class:"field"},h("span",null,"Member"),h("select",{value:String(f("rtMem",(activeMembers[0]&&activeMembers[0].id)||1)),onChange:(s,p,e)=>setF(s,"rtMem",e.target.value)},...activeMembers.map(m=>h("option",{value:String(m.id)},m.name)))),
                    h("label",{class:"field"},h("span",null,"Count"),h("input",{type:"number",min:"1",max:"10",value:String(f("rtCnt",1)),onInput:(s,p,e)=>setF(s,"rtCnt",e.target.value)})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary btn-sm"},"Issue Manual Ticket(s)"))
                  )
                ),
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Create New Raffle Campaign"),
                  h("form",{class:"form-grid",style:{"margin-top":"10px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"submitNewRaffleCampaign",[f("rcTitle",""),f("rcDesc",""),f("rcDate","2026-12-31"),f("rcPrizes","Grand Prize: ₱10,000 Cash")],"Created raffle campaign!");}},
                    h("label",{class:"field"},h("span",null,"Title"),h("input",{value:f("rcTitle",""),onInput:(s,p,e)=>setF(s,"rcTitle",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Draw Date"),h("input",{type:"date",value:f("rcDate","2026-12-31"),onInput:(s,p,e)=>setF(s,"rcDate",e.target.value)})),
                    h("label",{class:"field full"},h("span",null,"Prizes (one per line: Tier: Name)"),h("textarea",{rows:"2",value:f("rcPrizes","Grand Prize: ₱10,000 Cash"),onInput:(s,p,e)=>setF(s,"rcPrizes",e.target.value)})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary btn-sm"},"Create Campaign"))
                  )
                )
              ):null,
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"Ticket Drum ("+(rf.tickets||[]).length+")"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Ticket Code"),h("th",null,"Member"),h("th",null,"Source"))),
                  h("tbody",null,...(rf.tickets||[]).map(t=>h("tr",null,h("td",{class:"mono"},t.code),h("td",null,t.memberName),h("td",null,t.reason))))
                ))
              )
            );
          } else if(view==="approvals"){
            const pendingMems=members.filter(x=>x.status==="pending");
            const staffLoans=loans.filter(l=>l.status==="pending_staff"||l.status==="approved");
            const boardLoans=loans.filter(l=>l.status==="pending_board");
            const pcVouchers=(pc.vouchers||[]).filter(v=>v.status==="requested"||v.status==="approved");
            const cmLoans=loans.filter(l=>l.status==="awaiting_comakers");
            body=__pe.frag(
              !isStaff?h("div",{class:"alert alert-warning"},"You are viewing the Approvals Queue in read-only mode. Switch to Staff or Director to take action."):null,
              h("div",{class:"card"},
                h("h2",{class:"card-title"},"1. Pending Membership Signups ("+pendingMems.length+")"),
                pendingMems.length===0?h("p",{class:"muted"},"No pending signups."):
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Code"),h("th",null,"Applicant"),h("th",null,"Dept"),h("th",{class:"num"},"Pledged CBU"),h("th",null,"Action"))),
                  h("tbody",null,...pendingMems.map(m=>h("tr",null,h("td",{class:"mono"},m.memberCode),h("td",null,m.name),h("td",null,m.department),h("td",{class:"num"},peso(m.pledgedShareCapital)),h("td",{class:"row-actions"},isStaff?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitMemberDecision",[Number(m.id),"approve",""],"Approved "+m.name)},"Approve"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitMemberDecision",[Number(m.id),"reject",""],"Rejected "+m.name)},"Reject")
                  ):"Read-only"))))
                ))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"2. Staff Loan Review & Disbursement ("+staffLoans.length+")"),
                staffLoans.length===0?h("p",{class:"muted"},"No loans awaiting staff review or disbursement."):
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan #"),h("th",null,"Borrower"),h("th",{class:"num"},"Principal"),h("th",null,"Status"),h("th",null,"Action"))),
                  h("tbody",null,...staffLoans.map(l=>h("tr",null,h("td",{class:"mono"},l.loanNumber),h("td",null,l.memberName),h("td",{class:"num"},peso(l.principal)),h("td",null,statusBadge(l.status)),h("td",{class:"row-actions"},isStaff?(l.status==="pending_staff"?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitStaffLoanDecision",[Number(l.id),"approve",""],"Loan reviewed & endorsed")},"Endorse"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitStaffLoanDecision",[Number(l.id),"reject",""],"Loan rejected")},"Reject")
                  ):h("button",{type:"button",class:"btn btn-accent btn-sm",onClick:(s,p,_ev)=>run(s,"submitDisburseLoan",[Number(l.id)],"Loan disbursed!")},"Disburse Funds")):"Read-only"))))
                ))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"3. Board Loan Queue ("+boardLoans.length+")"),
                boardLoans.length===0?h("p",{class:"muted"},"No high-value loans pending Board quorum."):
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Loan #"),h("th",null,"Borrower"),h("th",{class:"num"},"Principal"),h("th",null,"Votes"),h("th",null,"Director Vote"))),
                  h("tbody",null,...boardLoans.map(l=>h("tr",null,h("td",{class:"mono"},l.loanNumber),h("td",null,l.memberName),h("td",{class:"num"},peso(l.principal)),h("td",null,String((l.boardVotes||[]).length)+" vote(s)"),h("td",{class:"row-actions"},isDir?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitBoardLoanDecision",[Number(l.id),"approve","Approved by Board"],"Voted Approve")},"Vote Approve"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitBoardLoanDecision",[Number(l.id),"reject","Rejected"],"Voted Reject")},"Vote Reject")
                  ):"Director only"))))
                ))
              ),
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"4. Petty Cash Approvals ("+pcVouchers.length+") & 5. Awaiting Co-Makers ("+cmLoans.length+")"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Voucher"),h("th",null,"Payee"),h("th",{class:"num"},"Amount"),h("th",null,"Status"),h("th",null,"Action"))),
                  h("tbody",null,...pcVouchers.map(v=>h("tr",null,h("td",{class:"mono"},v.voucherNumber),h("td",null,v.payee),h("td",{class:"num"},peso(v.amount)),h("td",null,statusBadge(v.status)),h("td",{class:"row-actions"},isStaff?(v.status==="requested"?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"approve",0,""],"Approved voucher")},"Approve"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"reject",0,""],"Rejected voucher")},"Reject")
                  ):h("button",{type:"button",class:"btn btn-accent btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"disburse",0,""],"Disbursed voucher")},"Disburse")):"—"))))
                ))
              )
            );
          } else if(view==="employees"){
            const tab=s.subTab||"loans";
            body=__pe.frag(
              h("div",{class:"tabs"},
                h("button",{type:"button",class:"tab-btn"+(tab==="loans"?" active":""),onClick:(s,p,_ev)=>{s.subTab="loans";}},"Configurable Loan Products"),
                h("button",{type:"button",class:"tab-btn"+(tab==="roles"?" active":""),onClick:(s,p,_ev)=>{s.subTab="roles";}},"Employees & Roles"),
                h("button",{type:"button",class:"tab-btn"+(tab==="inventory"?" active":""),onClick:(s,p,_ev)=>{s.subTab="inventory";}},"Store Inventory"),
                h("button",{type:"button",class:"tab-btn"+(tab==="audit"?" active":""),onClick:(s,p,_ev)=>{s.subTab="audit";}},"Audit Trail")
              ),
              tab==="loans"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Loan Product Configurations"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Code"),h("th",null,"Name"),h("th",null,"Rate / Method"),h("th",{class:"num"},"Max Amount"),h("th",null,"Co-Makers"),h("th",{class:"num"},"Board Threshold"))),
                  h("tbody",null,...cfgs.map(c=>h("tr",null,h("td",{class:"mono"},c.code),h("td",null,c.name),h("td",null,c.annualRate+"% "+c.interestMethod),h("td",{class:"num"},peso(c.maxAmount)),h("td",null,String(c.requiredCoMakers)),h("td",{class:"num"},peso(c.boardApprovalAbove)))))
                ))
              ):tab==="roles"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Cooperative Members, Employees & Board Roles"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Code"),h("th",null,"Name"),h("th",null,"Role"),h("th",{class:"num"},"Salary"),h("th",null,"Status"),h("th",null,"Action"))),
                  h("tbody",null,...members.map(m=>h("tr",null,h("td",{class:"mono"},m.memberCode),h("td",null,m.name),h("td",null,m.role),h("td",{class:"num"},peso(m.monthlySalary)),h("td",null,statusBadge(m.status)),h("td",null,isDir?h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>run(s,"employeesSaveRoles",[Number(m.id),!m.isEmployee,!m.isEmployee?"loan_officer":"none",!m.isEmployee?32000:0,!!m.isDirector,m.boardRole||"none"],"Updated role for "+m.name)},m.isEmployee?"Revoke Staff":"Make Staff"):"—"))))
                ))
              ):tab==="inventory"?h("div",{class:"card"},
                h("h2",{class:"card-title"},"Coop Mart Store Inventory"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"SKU"),h("th",null,"Product"),h("th",null,"Category"),h("th",{class:"num"},"Member Price"),h("th",{class:"num"},"Stock"),h("th",null,"Restock"))),
                  h("tbody",null,...prods.map(pr=>h("tr",null,h("td",{class:"mono"},pr.sku),h("td",null,pr.name),h("td",null,pr.category),h("td",{class:"num"},peso(pr.memberPrice)),h("td",{class:"num"},String(pr.stock)),h("td",null,isStaff?h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>run(s,"employeesSaveProduct",[Object.assign({},pr,{stock:Number(pr.stock||0)+5})],"Restocked +5 "+pr.sku)},"+5 Stock"):"—"))))
                ))
              ):h("div",{class:"card"},
                h("h2",{class:"card-title"},"Audit Trail (Latest 25)"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Time"),h("th",null,"Actor"),h("th",null,"Action"),h("th",null,"Target"),h("th",null,"Note"))),
                  h("tbody",null,...audits.slice(0,25).map(a=>h("tr",null,h("td",{class:"mono"},String(a.createdAt||"").slice(0,16)),h("td",null,a.actorName),h("td",null,a.action),h("td",{class:"mono"},a.target),h("td",null,a.note))))
                ))
              )
            );
          } else if(view==="board"){
            const dirs=members.filter(x=>x.isDirector&&x.status==="active");
            const boardLoans=loans.filter(l=>l.status==="pending_board");
            body=__pe.frag(
              !isDir?h("div",{class:"alert alert-warning"},"Board governance actions require a Director seat. Switch to Elena Santos, David Lim, or Ramon Torres to file resolutions and cast quorum votes."):null,
              h("div",{class:"grid grid-4"},
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Active Directors"),h("div",{class:"stat-value"},String(dirs.length)),h("div",{class:"stat-note"},"Quorum: "+String(Math.max(2,Math.ceil(dirs.length/2))))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Open Resolutions"),h("div",{class:"stat-value"},String(resolutions.filter(r=>r.status==="open").length))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"High-Value Loans"),h("div",{class:"stat-value"},String(boardLoans.length))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Treasury Cash"),h("div",{class:"stat-value"},peso(bs.cashOnHand)))
              ),
              isDir?h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"File New Board Resolution"),
                h("form",{class:"form-grid",style:{"margin-top":"10px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"submitResolution",[f("rTitle",""),f("rCat","Treasury & Petty Cash"),f("rSum","")],"Filed new board resolution!");setF(s,"rTitle","");setF(s,"rSum","");}},
                  h("label",{class:"field"},h("span",null,"Resolution Title"),h("input",{value:f("rTitle",""),onInput:(s,p,e)=>setF(s,"rTitle",e.target.value)})),
                  h("label",{class:"field"},h("span",null,"Category"),h("input",{value:f("rCat","Treasury & Petty Cash"),onInput:(s,p,e)=>setF(s,"rCat",e.target.value)})),
                  h("label",{class:"field full"},h("span",null,"Summary"),h("textarea",{rows:"2",value:f("rSum",""),onInput:(s,p,e)=>setF(s,"rSum",e.target.value)})),
                  h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary"},"File Resolution"))
                )
              ):null,
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"Board Resolutions & Voting Ledger"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Code"),h("th",null,"Title"),h("th",null,"Proponent"),h("th",null,"Votes"),h("th",null,"Status"),h("th",null,"Vote"))),
                  h("tbody",null,...resolutions.map(r=>h("tr",null,h("td",{class:"mono"},r.code),h("td",null,h("strong",null,r.title),h("div",{class:"muted",style:{"font-size":".82rem"}},r.summary)),h("td",null,r.proposedBy),h("td",null,String((r.votes||[]).length)+" vote(s)"),h("td",null,statusBadge(r.status)),h("td",{class:"row-actions"},(isDir&&r.status==="open")?__pe.frag(
                    h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitResolutionVote",[Number(r.id),"approve",""],"Voted Approve")},"Approve"),
                    h("button",{type:"button",class:"btn btn-sm",onClick:(s,p,_ev)=>run(s,"submitResolutionVote",[Number(r.id),"abstain",""],"Voted Abstain")},"Abstain"),
                    h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitResolutionVote",[Number(r.id),"reject",""],"Voted Reject")},"Reject")
                  ):"—"))))
                ))
              )
            );
          } else if(view==="petty-cash"){
            const low=Number(pc.balance||0)<=Number(pc.lowThreshold||5000);
            body=__pe.frag(
              low?h("div",{class:"alert alert-warning"},"⚠ Petty cash balance is below the low-water threshold ("+peso(pc.lowThreshold)+"). Please replenish."):null,
              h("div",{class:"grid grid-3"},
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Petty Cash Balance"),h("div",{class:"stat-value"},peso(pc.balance)),h("div",{class:"stat-note"},"Custodian: "+(pc.custodianName||"Sofia Cruz"))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Fund Ceiling"),h("div",{class:"stat-value"},peso(pc.fundLimit))),
                h("div",{class:"stat-card"},h("div",{class:"stat-label"},"Replenishable Room"),h("div",{class:"stat-value"},peso(Math.max(0,(pc.fundLimit||25000)-(pc.balance||0)))))
              ),
              isStaff?h("div",{class:"grid grid-2",style:{"margin-top":"16px"}},
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Request Petty Cash Voucher (PCV)"),
                  h("form",{class:"form-grid",style:{"margin-top":"10px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"submitPettyVoucher",[f("pPayee",""),f("pCat","Office Supplies"),f("pPurp",""),Number(f("pAmt",1500)),f("pRef","EST-201")],"Voucher requested!");setF(s,"pPayee","");}},
                    h("label",{class:"field"},h("span",null,"Payee"),h("input",{value:f("pPayee",""),onInput:(s,p,e)=>setF(s,"pPayee",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Category"),h("input",{value:f("pCat","Office Supplies"),onInput:(s,p,e)=>setF(s,"pCat",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Amount (₱)"),h("input",{type:"number",min:"1",value:String(f("pAmt",1500)),onInput:(s,p,e)=>setF(s,"pAmt",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Reference"),h("input",{value:f("pRef","EST-201"),onInput:(s,p,e)=>setF(s,"pRef",e.target.value)})),
                    h("label",{class:"field full"},h("span",null,"Purpose"),h("input",{value:f("pPurp",""),onInput:(s,p,e)=>setF(s,"pPurp",e.target.value)})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-primary btn-sm"},"Submit PCV Request"))
                  )
                ),
                h("div",{class:"card"},
                  h("h2",{class:"card-title"},"Replenish Fund from Treasury"),
                  h("form",{class:"form-grid",style:{"margin-top":"10px"},onSubmit:(s,p,e)=>{e.preventDefault();run(s,"submitReplenish",[Number(f("repAmt",3000)),f("repNote","Treasury replenishment")],"Petty cash replenished!");}},
                    h("label",{class:"field"},h("span",null,"Amount (₱)"),h("input",{type:"number",min:"1",value:String(f("repAmt",3000)),onInput:(s,p,e)=>setF(s,"repAmt",e.target.value)})),
                    h("label",{class:"field"},h("span",null,"Note"),h("input",{value:f("repNote","Treasury replenishment"),onInput:(s,p,e)=>setF(s,"repNote",e.target.value)})),
                    h("div",{class:"field full"},h("button",{type:"submit",class:"btn btn-accent btn-sm"},"Replenish Fund"))
                  )
                )
              ):null,
              h("div",{class:"card",style:{"margin-top":"16px"}},
                h("h2",{class:"card-title"},"Petty Cash Vouchers"),
                h("div",{class:"table-wrap"},h("table",null,
                  h("thead",null,h("tr",null,h("th",null,"Voucher #"),h("th",null,"Payee"),h("th",null,"Purpose"),h("th",{class:"num"},"Amount"),h("th",null,"Status"),h("th",null,"Workflow"))),
                  h("tbody",null,...(pc.vouchers||[]).map(v=>h("tr",null,h("td",{class:"mono"},v.voucherNumber),h("td",null,v.payee),h("td",null,v.purpose),h("td",{class:"num"},peso(v.amount)),h("td",null,statusBadge(v.status)),h("td",{class:"row-actions"},isStaff?(
                    v.status==="requested"?__pe.frag(h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"approve",0,""],"Approved")},"Approve"),h("button",{type:"button",class:"btn btn-danger btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"reject",0,""],"Rejected")},"Reject")):
                    v.status==="approved"?h("button",{type:"button",class:"btn btn-accent btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"disburse",0,""],"Disbursed")},"Disburse"):
                    v.status==="disbursed"?h("button",{type:"button",class:"btn btn-primary btn-sm",onClick:(s,p,_ev)=>run(s,"submitVoucherStep",[Number(v.id),"liquidate",Number(v.amount),"OR-LIQ"] ,"Liquidated!")},"Liquidate"):h("span",{class:"muted"},"Done")
                  ):"—"))))
                ))
              )
            );
          }

          const navLink=(href,label,pill)=>h("a",{class:"nav-link"+(path===href?" active":""),href},h("span",null,label),Number(pill)>0?h("span",{class:"nav-pill"},String(pill)):null);
          return h("div",{class:"layout"},
            h("aside",{class:"sidebar"},
              h("div",{class:"brand"},h("div",{class:"brand-mark"},"BC"),h("div",null,h("div",{class:"brand-title"},"BayaniCoop"),h("div",{class:"brand-sub"},"Member & Treasury Portal"))),
              h("div",{class:"nav-section-label"},"Member Services"),
              h("nav",{class:"nav-list"},
                navLink("/","Dashboard",0),
                navLink("/balances","Balance View",0),
                navLink("/savings","Savings & CBU",0),
                navLink("/loans","Loans & Co-Makers",badges.pendingCoMaker),
                navLink("/appliances","Appliance Loans",0),
                navLink("/store","Online Store",isStaff?badges.pendingOrders:0),
                navLink("/raffles","Raffle Draws",0)
              ),
              h("div",{class:"nav-section-label"},"Operations & Governance"),
              h("nav",{class:"nav-list"},
                navLink("/approvals","Approvals Queue",badges.pendingApprovals),
                navLink("/employees","Employees & Config",0),
                navLink("/board","Board of Directors",badges.pendingBoard),
                navLink("/petty-cash","Petty Cash",0)
              ),
              h("div",{class:"sidebar-footer"},
                h("div",{class:"user-chip"},
                  h("div",{class:"user-chip-name"},me.name||"Member"),
                  h("div",{class:"user-chip-role"},(me.memberCode||"")+" · "+(me.role||"Member"))
                ),
                h("div",{class:"row-actions",style:{"margin-top":"8px"}},
                  h("a",{class:"btn btn-sm",href:"/_lyn/studio","data-reload":"",style:{flex:"1","text-align":"center"}},"Studio"),
                  h("button",{type:"button",class:"btn btn-sm",style:{flex:"1"},onClick:async(s,p,_ev)=>{await window.__lyn.callServer("signOut",[]);window.__lyn.navigate("/login",{reload:true});}},"Sign Out")
                )
              )
            ),
            h("div",{class:"main-col"},
              h("header",{class:"topbar"},
                h("div",null,h("h1",null,p.title||"BayaniCoop"),p.subtitle?h("div",{class:"topbar-sub"},p.subtitle):null),
                h("div",{class:"topbar-actions"},
                  h("span",{class:"badge badge-primary"},"CBU: "+peso(me.shareCapital)),
                  h("span",{class:"badge badge-success"},"Savings: "+peso(me.regularSavings)),
                  h("span",{class:"badge badge-info"},"Pts: "+String(me.rewardPoints||0))
                )
              ),
              h("main",{class:"content"},
                s.flash?h("div",{class:"alert alert-success",style:{"margin-bottom":"12px"}},s.flash):null,
                s.err?h("div",{class:"alert alert-danger",style:{"margin-bottom":"12px"}},s.err):null,
                body
              )
            )
          );
        };
        """
        let regs = views.map { v in
            "window.__lyn&&window.__lyn.register(\"CoopPage_\(v)\",{blocks:{0:__coopRender}});"
        }.joined(separator: "\n")
        return coreFn + "\n" + regs
    }()
}
