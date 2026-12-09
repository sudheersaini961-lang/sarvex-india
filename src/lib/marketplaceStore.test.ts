import test, { beforeEach, afterEach, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { pathToFileURL } from 'node:url';
import React, { StrictMode, act } from 'react';
import { createRoot } from 'react-dom/client';
import { build, stop as stopEsbuild } from 'esbuild';
import {
  MARKETPLACE_WRITES_ENABLED,
  PENDING_CHECKOUT_STORAGE_KEY,
  resolveEffectiveMarketplaceWritesEnabled,
  getVerifiedMarketplaceRole,
  syncSupabase,
  refreshCurrentUserRole,
  loginUserWithSupabase,
  logoutUser,
  setActiveRole,
  ensureMarketplaceStoreListeners,
  teardownMarketplaceStoreListeners,
  handleSupabaseConfigChange,
  getMarketplaceStoreSnapshot,
  addToCart,
  updateCartQuantity,
  removeFromCart,
  clearCart,
  toggleWishlist,
  placeOrder,
  cancelOrder,
  cancelOrderItem,
  updateOrderItemsStatus,
  updateOrderStatus,
  uploadProductImage,
  uploadKycDocument,
  updateCustomerProfile,
  saveCustomerAddress,
  deleteCustomerAddress,
  registerSeller,
  setSellerStatus,
  approveSeller,
  rejectSeller,
  suspendSeller,
  updateSellerCommission,
  addProduct,
  updateProduct,
  moderateProduct,
  archiveProduct,
  archiveSellerShop,
  saveCategory,
  deleteCategory,
  saveBanner,
  deleteBanner,
  recordSellerPayout,
  updatePayoutStatus,
  addReview,
  markReviewHelpful,
  __configureMarketplaceStoreForTests,
} from './marketplaceStore';

const ADMIN_UID = '11111111-1111-4111-8111-111111111111';
const SELLER_UID = '22222222-2222-4222-8222-222222222222';
const CUSTOMER_UID = '33333333-3333-4333-8333-333333333333';
const SHOP_ID = '44444444-4444-4444-8444-444444444444';
const PRODUCT_ID = '55555555-5555-4555-8555-555555555555';
const ORDER_ID = '66666666-6666-4666-8666-666666666666';
const ORDER_ITEM_ID = '77777777-7777-4777-8777-777777777777';

const projectRequire = createRequire(import.meta.url);

function createNodeProjectExternalResolverPlugin(extraResolvers?: (args: { path: string }) => { path: string; external: boolean } | null) {
  return {
    name: 'resolve-external-from-project',
    setup(b: any) {
      b.onResolve({ filter: /.*/ }, (args: { path: string }) => {
        if (extraResolvers) {
          const custom = extraResolvers(args);
          if (custom) return custom;
        }
        if (
          args.path === 'react' ||
          args.path === 'react-dom' ||
          args.path === 'react/jsx-runtime' ||
          args.path === 'lucide-react' ||
          args.path === '@supabase/supabase-js'
        ) {
          return {
            path: pathToFileURL(projectRequire.resolve(args.path)).href,
            external: true,
          };
        }
        return undefined;
      });
    },
  };
}

function createMemoryStorage(): Storage {
  const store = new Map<string, string>();
  return {
    get length() {
      return store.size;
    },
    clear() {
      store.clear();
    },
    getItem(key: string) {
      return store.has(key) ? store.get(key)! : null;
    },
    key(index: number) {
      return Array.from(store.keys())[index] ?? null;
    },
    removeItem(key: string) {
      store.delete(key);
    },
    setItem(key: string, value: string) {
      store.set(key, String(value));
    },
  };
}

function createFakeDomEnvironment(storage: Storage) {
  const winBus = new EventTarget();
  const docBus = new EventTarget();

  class FakeNode extends EventTarget {
    nodeType: number;
    nodeName: string;
    ownerDocument: any;
    parentNode: FakeNode | null = null;
    childNodes: FakeNode[] = [];
    style: Record<string, string> = new Proxy(
      {},
      {
        set: () => true,
        get: () => '',
      }
    );

    constructor(nodeType: number, nodeName: string, ownerDocument: any) {
      super();
      this.nodeType = nodeType;
      this.nodeName = nodeName;
      this.ownerDocument = ownerDocument;
    }

    get firstChild(): FakeNode | null {
      return this.childNodes[0] ?? null;
    }

    get lastChild(): FakeNode | null {
      return this.childNodes[this.childNodes.length - 1] ?? null;
    }

    get nextSibling(): FakeNode | null {
      if (!this.parentNode) return null;
      const idx = this.parentNode.childNodes.indexOf(this);
      return idx >= 0 ? this.parentNode.childNodes[idx + 1] ?? null : null;
    }

    get previousSibling(): FakeNode | null {
      if (!this.parentNode) return null;
      const idx = this.parentNode.childNodes.indexOf(this);
      return idx > 0 ? this.parentNode.childNodes[idx - 1] ?? null : null;
    }

    get parentElement(): FakeNode | null {
      return this.parentNode && this.parentNode.nodeType === 1 ? this.parentNode : null;
    }

    appendChild(child: FakeNode): FakeNode {
      return this.insertBefore(child, null);
    }

    insertBefore(newNode: FakeNode, refNode: FakeNode | null): FakeNode {
      if (newNode.nodeType === 11) {
        const fragChildren = [...newNode.childNodes];
        for (const fc of fragChildren) {
          this.insertBefore(fc, refNode);
        }
        return newNode;
      }
      if (newNode.parentNode) {
        newNode.parentNode.removeChild(newNode);
      }
      newNode.parentNode = this;
      if (!refNode) {
        this.childNodes.push(newNode);
      } else {
        const idx = this.childNodes.indexOf(refNode);
        if (idx === -1) {
          this.childNodes.push(newNode);
        } else {
          this.childNodes.splice(idx, 0, newNode);
        }
      }
      return newNode;
    }

    removeChild(child: FakeNode): FakeNode {
      const idx = this.childNodes.indexOf(child);
      if (idx !== -1) {
        this.childNodes.splice(idx, 1);
        child.parentNode = null;
      }
      return child;
    }

    replaceChild(newChild: FakeNode, oldChild: FakeNode): FakeNode {
      this.insertBefore(newChild, oldChild);
      this.removeChild(oldChild);
      return oldChild;
    }

    get textContent(): string {
      return this.childNodes.map((c) => c.textContent).join('');
    }

    set textContent(val: string) {
      for (const c of [...this.childNodes]) {
        c.parentNode = null;
      }
      this.childNodes = [];
      if (val !== undefined && val !== null && String(val) !== '') {
        this.appendChild(new FakeText(String(val), this.ownerDocument));
      }
    }
  }

  class FakeText extends FakeNode {
    private _data: string;
    constructor(data: string, ownerDocument: any) {
      super(3, '#text', ownerDocument);
      this._data = data;
    }
    get data(): string {
      return this._data;
    }
    set data(val: string) {
      this._data = String(val ?? '');
    }
    get nodeValue(): string {
      return this._data;
    }
    set nodeValue(val: string) {
      this._data = String(val ?? '');
    }
    get textContent(): string {
      return this._data;
    }
    set textContent(val: string) {
      this._data = String(val ?? '');
    }
  }

  class FakeComment extends FakeNode {
    data: string;
    constructor(data: string, ownerDocument: any) {
      super(8, '#comment', ownerDocument);
      this.data = data;
    }
    get textContent(): string {
      return '';
    }
    set textContent(_val: string) {}
  }

  class FakeElement extends FakeNode {
    tagName: string;
    namespaceURI: string;
    attributesMap = new Map<string, string>();
    className = '';
    value = '';
    disabled = false;
    checked = false;
    type = '';
    htmlFor = '';
    placeholder = '';
    required = false;
    minLength = -1;
    maxLength = -1;

    constructor(tagName: string, ownerDocument: any, ns = 'http://www.w3.org/1999/xhtml') {
      super(1, tagName.toUpperCase(), ownerDocument);
      this.tagName = tagName.toUpperCase();
      this.namespaceURI = ns;
    }

    setAttribute(name: string, val: string): void {
      const strVal = String(val);
      this.attributesMap.set(name, strVal);
      if (name === 'class') this.className = strVal;
      if (name === 'disabled') this.disabled = strVal !== 'false';
      if (name === 'type') this.type = strVal;
    }

    getAttribute(name: string): string | null {
      return this.attributesMap.has(name) ? this.attributesMap.get(name)! : null;
    }

    removeAttribute(name: string): void {
      this.attributesMap.delete(name);
      if (name === 'disabled') this.disabled = false;
    }

    hasAttribute(name: string): boolean {
      return this.attributesMap.has(name);
    }

    override dispatchEvent(ev: Event): boolean {
      let current: any = this;
      const prop = Object.getOwnPropertyDescriptor(ev, 'target');
      if (!prop || prop.configurable) {
        Object.defineProperty(ev, 'target', { value: this, configurable: true });
      }
      while (current) {
        const curProp = Object.getOwnPropertyDescriptor(ev, 'currentTarget');
        if (!curProp || curProp.configurable) {
          Object.defineProperty(ev, 'currentTarget', { value: current, configurable: true });
        }
        EventTarget.prototype.dispatchEvent.call(current, ev);
        if ((ev as any).cancelBubble) break;
        current = current.parentNode ?? (current === documentObj ? winBus : null);
      }
      return !ev.defaultPrevented;
    }

    click(): void {
      if (this.disabled) return;
      const ev = new Event('click', { bubbles: true, cancelable: true });
      this.dispatchEvent(ev);
    }

    querySelectorAll(predicate: (el: FakeElement) => boolean): FakeElement[] {
      const out: FakeElement[] = [];
      const visit = (n: FakeNode) => {
        if (n instanceof FakeElement && predicate(n)) out.push(n);
        for (const c of n.childNodes) visit(c);
      };
      visit(this);
      return out;
    }
  }

  class FakeFragment extends FakeNode {
    constructor(ownerDocument: any) {
      super(11, '#document-fragment', ownerDocument);
    }
  }

  const documentObj: any = Object.assign(docBus, {
    nodeType: 9,
    nodeName: '#document',
    activeElement: null,
    defaultView: winBus,
    createElement: (tag: string) => new FakeElement(tag, documentObj),
    createElementNS: (ns: string, tag: string) => new FakeElement(tag, documentObj, ns),
    createTextNode: (text: string) => new FakeText(String(text ?? ''), documentObj),
    createComment: (text: string) => new FakeComment(String(text ?? ''), documentObj),
    createDocumentFragment: () => new FakeFragment(documentObj),
    createEvent: () => new Event('custom', { bubbles: true, cancelable: true }),
    documentElement: null as any,
    head: null as any,
    body: null as any,
  });

  documentObj.documentElement = new FakeElement('html', documentObj);
  documentObj.head = new FakeElement('head', documentObj);
  documentObj.body = new FakeElement('body', documentObj);
  documentObj.documentElement.appendChild(documentObj.head);
  documentObj.documentElement.appendChild(documentObj.body);

  (winBus as any).document = documentObj;
  (winBus as any).localStorage = storage;
  (winBus as any).Node = FakeNode;
  (winBus as any).Element = FakeElement;
  (winBus as any).HTMLElement = FakeElement;
  (winBus as any).HTMLInputElement = FakeElement;
  (winBus as any).HTMLIFrameElement = FakeElement;
  (winBus as any).Text = FakeText;
  (winBus as any).navigator = { userAgent: 'node-test' };

  return { windowObj: winBus as any, documentObj, FakeElement };
}

function makeAnonJwt(role = 'anon'): string {
  const header = Buffer.from(JSON.stringify({ alg: 'HS256', typ: 'JWT' })).toString('base64url');
  const payload = Buffer.from(JSON.stringify({ role, iss: 'supabase', ref: 'sarvextestproj' })).toString('base64url');
  return `${header}.${payload}.testsignature`;
}

interface MockSupabaseOptions {
  userId?: string | null;
  sessionUserIdOverride?: string | null;
  email?: string;
  profileAccountRole?: string;
  isAdminRpcResult?: boolean | (() => Promise<{ data: unknown; error: unknown }>);
  isAdminRpcError?: { message: string } | null;
  sellerShopsRows?: Array<Record<string, unknown>>;
  runtimeWritesEnabled?: boolean;
  productsRows?: Array<Record<string, unknown>>;
  ordersRows?: Array<Record<string, unknown>>;
  getSessionDelayMs?: number;
  getUserDelayMs?: number;
  signInDelayMs?: number;
  profileUpdateDelayMs?: number;
  cartUpsertDelayMs?: number;
  placeOrderDelayMs?: number;
  placeOrderRpcHandler?: (params: Record<string, unknown>) => Promise<{ data: unknown; error: unknown }>;
  simulateOrderRls?: boolean;
  onWriteCalled?: (op: string) => void;
}

function createMockSupabase(opts: MockSupabaseOptions = {}) {
  let activeUid = opts.userId === undefined ? CUSTOMER_UID : opts.userId;
  const email = opts.email ?? 'user@example.test';
  let authSubscribeCount = 0;
  let authUnsubscribeCount = 0;
  let isAdminCalls = 0;
  let getUserCalls = 0;
  let signOutCalls = 0;
  const listeners = new Set<{ cb: (event: string, session: unknown) => Promise<void> | void; active: boolean }>();

  function buildQueryBuilder(table: string) {
    const filters: Record<string, unknown> = {};
    let pendingAction: 'select' | 'insert' | 'upsert' | 'update' | 'delete' = 'select';
    const builder: any = {
      select() {
        return builder;
      },
      eq(col: string, val: unknown) {
        filters[col] = val;
        return builder;
      },
      in() {
        return builder;
      },
      order() {
        return builder;
      },
      limit() {
        return builder;
      },
      async maybeSingle() {
        if (table === 'customer_profiles') {
          if (!activeUid) return { data: null, error: null };
          return {
            data: {
              owner_id: activeUid,
              email,
              display_name: 'Mock User',
              phone: '9876543210',
              account_role: opts.profileAccountRole ?? 'customer',
            },
            error: null,
          };
        }
        return { data: null, error: null };
      },
      async single() {
        return { data: null, error: null };
      },
      insert() {
        pendingAction = 'insert';
        opts.onWriteCalled?.(`insert:${table}`);
        return Promise.resolve({ data: null, error: null });
      },
      upsert() {
        pendingAction = 'upsert';
        opts.onWriteCalled?.(`upsert:${table}`);
        if (table === 'cart_items' && opts.cartUpsertDelayMs) {
          return new Promise((resolve) =>
            setTimeout(() => resolve({ data: null, error: null }), opts.cartUpsertDelayMs)
          );
        }
        return Promise.resolve({ data: null, error: null });
      },
      update() {
        pendingAction = 'update';
        opts.onWriteCalled?.(`update:${table}`);
        return builder;
      },
      delete() {
        pendingAction = 'delete';
        opts.onWriteCalled?.(`delete:${table}`);
        return builder;
      },
      then(resolve: (val: { data: any; error: null }) => void) {
        const finish = () => {
          if (pendingAction !== 'select') {
            resolve({ data: null, error: null });
            return;
          }
          if (table === 'seller_shops') {
            let rows = opts.sellerShopsRows ?? [];
            if (typeof filters.owner_id === 'string') {
              rows = rows.filter((r) => r.owner_id === filters.owner_id);
            }
            if (typeof filters.approval_status === 'string') {
              rows = rows.filter((r) => r.approval_status === filters.approval_status);
            }
            resolve({ data: rows, error: null });
            return;
          }
          if (table === 'products') {
            resolve({ data: opts.productsRows ?? [], error: null });
            return;
          }
          if (table === 'orders') {
            let rows = opts.ordersRows ?? [];
            if (typeof filters.customer_id === 'string') {
              rows = rows.filter((r) => r.customer_id === filters.customer_id);
            } else if (opts.simulateOrderRls && activeUid !== ADMIN_UID) {
              rows = rows.filter((r) => r.customer_id === activeUid);
            }
            resolve({ data: rows, error: null });
            return;
          }
          resolve({ data: [], error: null });
        };

        if (pendingAction === 'update' && table === 'customer_profiles' && opts.profileUpdateDelayMs) {
          setTimeout(finish, opts.profileUpdateDelayMs);
          return;
        }
        finish();
      },
    };
    return builder;
  }

  const client: any = {
    async rpc(fnName: string, params: Record<string, unknown> = {}) {
      if (fnName === 'get_marketplace_runtime_status') {
        return {
          data: { marketplace_writes_enabled: opts.runtimeWritesEnabled ?? false },
          error: null,
        };
      }
      if (fnName === 'is_sarvex_admin') {
        isAdminCalls += 1;
        if (typeof opts.isAdminRpcResult === 'function') {
          return opts.isAdminRpcResult();
        }
        if (opts.isAdminRpcError) {
          return { data: null, error: opts.isAdminRpcError };
        }
        return { data: Boolean(opts.isAdminRpcResult), error: null };
      }
      if (fnName === 'place_sarvex_order') {
        opts.onWriteCalled?.(`rpc:${fnName}`);
        if (opts.placeOrderDelayMs) {
          await new Promise((r) => setTimeout(r, opts.placeOrderDelayMs));
        }
        if (opts.placeOrderRpcHandler) {
          return opts.placeOrderRpcHandler(params);
        }
        return {
          data: {
            success: true,
            order_id: ORDER_ID,
            order_code: 'SRX-MOCK',
            total_amount: 500,
            active_total_amount: 500,
            cancelled_amount: 0,
            status: 'placed',
          },
          error: null,
        };
      }
      opts.onWriteCalled?.(`rpc:${fnName}`);
      return { data: null, error: { message: `Unexpected RPC write call: ${fnName}` } };
    },
    from(table: string) {
      return buildQueryBuilder(table);
    },
    storage: {
      from() {
        return {
          upload() {
            opts.onWriteCalled?.('storage:upload');
            return Promise.resolve({ error: { message: 'Unexpected storage upload' } });
          },
          getPublicUrl() {
            return { data: { publicUrl: '' } };
          },
          createSignedUrl() {
            return Promise.resolve({ data: null, error: { message: 'not implemented' } });
          },
        };
      },
    },
    auth: {
      async getSession() {
        if (opts.getSessionDelayMs) {
          await new Promise((r) => setTimeout(r, opts.getSessionDelayMs));
        }
        const sessionUid = opts.sessionUserIdOverride !== undefined ? opts.sessionUserIdOverride : activeUid;
        return {
          data: {
            session: sessionUid
              ? {
                  user: {
                    id: sessionUid,
                    email,
                    created_at: '2026-12-01T00:00:00.000Z',
                  },
                }
              : null,
          },
          error: null,
        };
      },
      async getUser() {
        getUserCalls += 1;
        if (opts.getUserDelayMs) {
          await new Promise((r) => setTimeout(r, opts.getUserDelayMs));
        }
        return {
          data: {
            user: activeUid
              ? {
                  id: activeUid,
                  email,
                  created_at: '2026-12-01T00:00:00.000Z',
                }
              : null,
          },
          error: activeUid ? null : { message: 'Not authenticated' },
        };
      },
      async signInWithPassword() {
        if (opts.signInDelayMs) {
          await new Promise((r) => setTimeout(r, opts.signInDelayMs));
        }
        return {
          data: {
            user: activeUid
              ? {
                  id: activeUid,
                  email,
                  created_at: '2026-12-01T00:00:00.000Z',
                }
              : null,
          },
          error: null,
        };
      },
      async signUp() {
        opts.onWriteCalled?.('auth:signUp');
        return { data: { user: null }, error: { message: 'Frozen' } };
      },
      async signOut() {
        signOutCalls += 1;
        return { error: null };
      },
      onAuthStateChange(cb: (event: string, session: unknown) => Promise<void> | void) {
        authSubscribeCount += 1;
        const entry = { cb, active: true };
        listeners.add(entry);
        return {
          data: {
            subscription: {
              unsubscribe() {
                if (entry.active) {
                  entry.active = false;
                  authUnsubscribeCount += 1;
                  listeners.delete(entry);
                }
              },
            },
          },
        };
      },
    },
    __setUid(nextUid: string | null) {
      activeUid = nextUid;
    },
    __metrics() {
      return {
        authSubscribeCount,
        authUnsubscribeCount,
        activeAuthListeners: listeners.size,
        isAdminCalls,
        getUserCalls,
        signOutCalls,
      };
    },
    async __emitAuth(event: string, uid: string | null) {
      activeUid = uid;
      for (const entry of Array.from(listeners)) {
        await entry.cb(
          event,
          uid ? { user: { id: uid, email } } : null
        );
      }
    },
  };

  return client;
}

async function buildEnabledTestStoreBundle(tmpPrefix: string) {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), tmpPrefix));
  const bundleOut = path.join(tmpDir, 'store-enabled.mjs');
  const storePath = path.resolve(process.cwd(), 'src/lib/marketplaceStore.ts');

  await build({
    stdin: {
      contents: `export * from ${JSON.stringify(storePath)};`,
      resolveDir: process.cwd(),
      loader: 'ts',
    },
    bundle: true,
    format: 'esm',
    platform: 'node',
    outfile: bundleOut,
    plugins: [
      createNodeProjectExternalResolverPlugin(),
      {
        name: 'test-only-enable-writes',
        setup(b) {
          b.onLoad({ filter: /marketplaceStore\.ts$/ }, async (args) => {
            assert.equal(path.resolve(args.path), storePath);
            const raw = fs.readFileSync(args.path, 'utf8');
            const patched = raw.replace(
              'export const MARKETPLACE_WRITES_ENABLED = false;',
              'export const MARKETPLACE_WRITES_ENABLED = true;'
            );
            assert.notEqual(patched, raw);
            return { contents: patched, loader: 'ts' };
          });
        },
      },
    ],
  });

  const mod = await import(pathToFileURL(bundleOut).href);
  return {
    tmpDir,
    mod,
    cleanup: () => fs.rmSync(tmpDir, { recursive: true, force: true }),
  };
}

let savedWindow: unknown;
let savedDocument: unknown;
let savedLocalStorage: unknown;
let savedFetch: unknown;
let savedActFlag: unknown;

beforeEach(() => {
  savedWindow = (globalThis as any).window;
  savedDocument = (globalThis as any).document;
  savedLocalStorage = (globalThis as any).localStorage;
  savedFetch = (globalThis as any).fetch;
  savedActFlag = (globalThis as any).IS_REACT_ACT_ENVIRONMENT;

  const storage = createMemoryStorage();
  const { windowObj, documentObj } = createFakeDomEnvironment(storage);
  (globalThis as any).localStorage = storage;
  (globalThis as any).window = windowObj;
  (globalThis as any).document = documentObj;
  (globalThis as any).IS_REACT_ACT_ENVIRONMENT = true;

  __configureMarketplaceStoreForTests({ supabaseProvider: () => null, resetState: true });
});

afterEach(() => {
  __configureMarketplaceStoreForTests({ supabaseProvider: null, resetState: true });
  if (savedWindow === undefined) delete (globalThis as any).window;
  else (globalThis as any).window = savedWindow;

  if (savedDocument === undefined) delete (globalThis as any).document;
  else (globalThis as any).document = savedDocument;

  if (savedLocalStorage === undefined) delete (globalThis as any).localStorage;
  else (globalThis as any).localStorage = savedLocalStorage;

  if (savedFetch === undefined) delete (globalThis as any).fetch;
  else (globalThis as any).fetch = savedFetch;

  if (savedActFlag === undefined) delete (globalThis as any).IS_REACT_ACT_ENVIRONMENT;
  else (globalThis as any).IS_REACT_ACT_ENVIRONMENT = savedActFlag;
});

after(async () => {
  await stopEsbuild();
});

test('F-01: admin role requires server RPC is_sarvex_admin() and never trusts profile account_role', async () => {
  const forgedProfileClient = createMockSupabase({
    userId: CUSTOMER_UID,
    profileAccountRole: 'admin',
    isAdminRpcResult: false,
    sellerShopsRows: [],
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => forgedProfileClient });

  await syncSupabase({ forceRestart: true });
  let snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser?.role, 'customer');
  assert.equal(snap.activeRole, 'customer');

  setActiveRole('admin');
  snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.activeRole, 'customer');
  assert.match(snap.roleNotice ?? '', /verified administrators/i);

  const verifiedAdminClient = createMockSupabase({
    userId: ADMIN_UID,
    profileAccountRole: 'customer',
    isAdminRpcResult: true,
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => verifiedAdminClient });
  await syncSupabase({ forceRestart: true });
  snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser?.role, 'admin');
});

test('F-01: archived approved seller shop is excluded from seller eligibility and RPC failure fails closed', async () => {
  const archivedSellerClient = createMockSupabase({
    userId: SELLER_UID,
    profileAccountRole: 'seller',
    isAdminRpcResult: false,
    sellerShopsRows: [
      { id: SHOP_ID, owner_id: SELLER_UID, approval_status: 'approved', is_archived: true },
    ],
  });
  assert.equal(await getVerifiedMarketplaceRole(archivedSellerClient, SELLER_UID), 'customer');

  const activeSellerClient = createMockSupabase({
    userId: SELLER_UID,
    profileAccountRole: 'customer',
    isAdminRpcResult: false,
    sellerShopsRows: [
      { id: SHOP_ID, owner_id: SELLER_UID, approval_status: 'approved', is_archived: true },
      { id: '44444444-4444-4444-8444-444444444445', owner_id: SELLER_UID, approval_status: 'approved', is_archived: false },
    ],
  });
  assert.equal(await getVerifiedMarketplaceRole(activeSellerClient, SELLER_UID), 'seller');

  const failingRpcClient = createMockSupabase({
    userId: ADMIN_UID,
    profileAccountRole: 'admin',
    isAdminRpcError: { message: 'RPC unavailable' },
    sellerShopsRows: [
      { id: SHOP_ID, owner_id: ADMIN_UID, approval_status: 'approved', is_archived: false },
    ],
  });
  assert.equal(await getVerifiedMarketplaceRole(failingRpcClient, ADMIN_UID), 'customer');
});

test('F-01 & F-06: refreshCurrentUserRole fails closed when disconnected, RPC errors, and refreshes verified admin', async () => {
  __configureMarketplaceStoreForTests({ supabaseProvider: () => null });
  assert.equal(await refreshCurrentUserRole(true), false);

  let failRpc = false;
  let adminVal = true;
  const dynamicClient = createMockSupabase({
    userId: ADMIN_UID,
    isAdminRpcResult: async () =>
      failRpc ? { data: null, error: { message: 'network drop' } } : { data: adminVal, error: null },
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => dynamicClient });

  adminVal = false;
  await syncSupabase({ forceRestart: true });
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'customer');

  adminVal = true;
  const promoted = await refreshCurrentUserRole(true);
  assert.equal(promoted, true);
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'admin');
  assert.equal(getMarketplaceStoreSnapshot().activeRole, 'admin');
  assert.ok(dynamicClient.__metrics().getUserCalls >= 1);

  failRpc = true;
  const failed = await refreshCurrentUserRole(true);
  assert.equal(failed, false);
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'customer');
  assert.equal(getMarketplaceStoreSnapshot().activeRole, 'customer');
});

test('F-02: MARKETPLACE_WRITES_ENABLED compile-time lock and runtime resolver stay fail-closed', () => {
  assert.equal(MARKETPLACE_WRITES_ENABLED, false);
  assert.equal(resolveEffectiveMarketplaceWritesEnabled({ marketplace_writes_enabled: true }), false);
  assert.equal(resolveEffectiveMarketplaceWritesEnabled({ marketplace_writes_enabled: false }), false);
  assert.equal(resolveEffectiveMarketplaceWritesEnabled(null), false);
  assert.equal(resolveEffectiveMarketplaceWritesEnabled({ marketplace_writes_enabled: true }, new Error('err')), false);
});

test('F-02: all 35 marketplace write entry points, aliases, uploads, and signup fail closed with zero DB or state mutations while frozen', async () => {
  const writeCalls: string[] = [];
  const adminClientWithRuntimeTrue = createMockSupabase({
    userId: ADMIN_UID,
    isAdminRpcResult: true,
    runtimeWritesEnabled: true,
    productsRows: [
      {
        id: PRODUCT_ID,
        seller_shop_id: SHOP_ID,
        product_name: 'Test Item',
        category: 'mobiles',
        price_inr: 500,
        mrp: 700,
        stock_quantity: 5,
        is_archived: false,
      },
    ],
    ordersRows: [
      {
        id: ORDER_ID,
        order_code: 'SRX-123',
        customer_id: ADMIN_UID,
        total_amount: 500,
        status: 'placed',
      },
    ],
    onWriteCalled: (op) => writeCalls.push(op),
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => adminClientWithRuntimeTrue });
  await syncSupabase({ forceRestart: true });

  assert.equal(getMarketplaceStoreSnapshot().marketplaceWritesEnabled, false);

  const sampleProduct = getMarketplaceStoreSnapshot().products[0];
  assert.ok(sampleProduct);

  const dummyImg = new File(['img-bytes'], 'product.png', { type: 'image/png' });
  const dummyKyc = new File(['kyc-bytes'], 'gst.pdf', { type: 'application/pdf' });

  const signUpRes = await loginUserWithSupabase('new@example.test', 'secret123', true, 'New User', '9876543210');
  assert.equal(signUpRes.success, false);
  assert.match(signUpRes.message, /paused|frozen/i);

  const frozenCalls: Array<[string, () => Promise<unknown>]> = [
    ['addToCart', () => addToCart(sampleProduct, 1)],
    ['updateCartQuantity', () => updateCartQuantity(PRODUCT_ID, 2)],
    ['removeFromCart', () => removeFromCart(PRODUCT_ID)],
    ['clearCart', () => clearCart()],
    ['toggleWishlist', () => toggleWishlist(PRODUCT_ID)],
    [
      'placeOrder',
      () =>
        placeOrder({
          customerName: 'User',
          customerPhone: '9876543210',
          shippingAddress: '10 MG Rd',
          city: 'Pune',
          state: 'Maharashtra',
          pincode: '411001',
        }),
    ],
    ['cancelOrder', () => cancelOrder(ORDER_ID)],
    ['cancelOrderItem', () => cancelOrderItem(ORDER_ITEM_ID)],
    ['updateOrderItemsStatus', () => updateOrderItemsStatus([ORDER_ITEM_ID], 'confirmed')],
    ['updateOrderStatus', () => updateOrderStatus(ORDER_ID, 'confirmed')],
    ['uploadProductImage', () => uploadProductImage(dummyImg)],
    ['uploadKycDocument', () => uploadKycDocument(dummyKyc, SHOP_ID)],
    ['updateCustomerProfile', () => updateCustomerProfile({ fullName: 'Changed', phone: '9876543210' })],
    [
      'saveCustomerAddress',
      () =>
        saveCustomerAddress({
          label: 'Home',
          fullName: 'User',
          phone: '9876543210',
          addressLine: '10 MG Rd',
          city: 'Pune',
          state: 'Maharashtra',
          pincode: '411001',
          isDefault: true,
        }),
    ],
    ['deleteCustomerAddress', () => deleteCustomerAddress(ORDER_ID)],
    [
      'registerSeller',
      () =>
        registerSeller({
          userId: ADMIN_UID,
          storeName: 'Store',
          ownerName: 'Owner',
          phone: '9876543210',
          email: 's@example.test',
          city: 'Pune',
          state: 'Maharashtra',
          pincode: '411001',
          pickupAddress: 'Addr',
        }),
    ],
    ['setSellerStatus', () => setSellerStatus(SHOP_ID, 'approved')],
    ['approveSeller', () => approveSeller(SHOP_ID)],
    ['rejectSeller', () => rejectSeller(SHOP_ID)],
    ['suspendSeller', () => suspendSeller(SHOP_ID)],
    ['updateSellerCommission', () => updateSellerCommission(SHOP_ID, 15)],
    [
      'addProduct',
      () =>
        addProduct({
          sellerId: SHOP_ID,
          sellerName: 'Store',
          title: 'New Prod',
          description: 'Desc',
          category: 'mobiles',
          price: 100,
          mrp: 150,
          stock: 3,
          imageUrl: '',
          isCodAvailable: true,
        }),
    ],
    [
      'updateProduct',
      () =>
        updateProduct(PRODUCT_ID, {
          title: 'Edited',
          description: 'Desc',
          category: 'mobiles',
          price: 100,
          mrp: 150,
          stock: 3,
          imageUrl: '',
        }),
    ],
    ['moderateProduct', () => moderateProduct(PRODUCT_ID, { isFeatured: true })],
    ['archiveProduct', () => archiveProduct(PRODUCT_ID, true)],
    ['archiveSellerShop', () => archiveSellerShop(SHOP_ID, true)],
    ['saveCategory', () => saveCategory({ name: 'Cat', slug: 'cat', iconName: 'Box', imageUrl: '' })],
    ['deleteCategory', () => deleteCategory('cat-mobiles')],
    [
      'saveBanner',
      () =>
        saveBanner({
          tag: 'Tag',
          title: 'Title',
          subtitle: 'Sub',
          ctaText: 'Go',
          ctaAction: 'explore',
          theme: 'blue',
          sortOrder: 1,
          isActive: true,
        }),
    ],
    ['deleteBanner', () => deleteBanner(ORDER_ID)],
    [
      'recordSellerPayout',
      () =>
        recordSellerPayout({
          sellerShopId: SHOP_ID,
          grossAmount: 500,
          commissionAmount: 50,
          payoutStatus: 'settled',
        }),
    ],
    ['updatePayoutStatus', () => updatePayoutStatus(ORDER_ID, 'settled')],
    ['addReview', () => addReview(PRODUCT_ID, { customerName: 'User', rating: 5, title: 'Great', comment: 'Nice' })],
    ['markReviewHelpful', () => markReviewHelpful(ORDER_ID)],
  ];

  assert.equal(frozenCalls.length, 34);
  for (const [name, fn] of frozenCalls) {
    await assert.rejects(fn, /paused/i, `Expected ${name} to fail closed while frozen`);
  }

  assert.deepEqual(writeCalls, []);
  assert.equal(getMarketplaceStoreSnapshot().cart.length, 0);
  assert.equal(getMarketplaceStoreSnapshot().wishlistIds.length, 0);
});

test('F-03: store-level singleton listeners prevent duplicate subscriptions and unsubscribe old client on config swap', async () => {
  const clientA = createMockSupabase({ userId: CUSTOMER_UID });
  const clientB = createMockSupabase({ userId: SELLER_UID });
  let current = clientA;

  __configureMarketplaceStoreForTests({ supabaseProvider: () => current });

  ensureMarketplaceStoreListeners();
  ensureMarketplaceStoreListeners();
  ensureMarketplaceStoreListeners();

  assert.equal(clientA.__metrics().authSubscribeCount, 1);
  assert.equal(clientA.__metrics().activeAuthListeners, 1);
  assert.equal(clientA.__metrics().authUnsubscribeCount, 0);

  current = clientB;
  (globalThis as any).window.dispatchEvent(new CustomEvent('sarvex:supabase_config_changed'));
  await new Promise((r) => setTimeout(r, 10));

  assert.equal(clientA.__metrics().authUnsubscribeCount, 1);
  assert.equal(clientA.__metrics().activeAuthListeners, 0);
  assert.equal(clientB.__metrics().authSubscribeCount, 1);
  assert.equal(clientB.__metrics().activeAuthListeners, 1);

  const preUser = getMarketplaceStoreSnapshot().currentUser?.id;
  assert.equal(preUser, SELLER_UID);
  await clientA.__emitAuth('SIGNED_OUT', null);
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.id, SELLER_UID);

  teardownMarketplaceStoreListeners();
  assert.equal(clientB.__metrics().authUnsubscribeCount, 1);
  assert.equal(clientB.__metrics().activeAuthListeners, 0);
});

test('F-03: React useMarketplace() StrictMode mount/unmount and multi-consumer ref-count manage singleton listener cleanly', async () => {
  const client = createMockSupabase({ userId: CUSTOMER_UID });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => client });

  const { useMarketplace } = await import('./marketplaceStore');
  function Consumer({ label }: { label: string }) {
    const { currentUser } = useMarketplace();
    return React.createElement('span', { 'data-consumer': label }, currentUser?.email ?? 'guest');
  }

  const container = (globalThis as any).document.createElement('div');
  const root = createRoot(container);

  await act(async () => {
    root.render(
      React.createElement(
        StrictMode,
        null,
        React.createElement(Consumer, { label: 'one' }),
        React.createElement(Consumer, { label: 'two' })
      )
    );
  });
  await new Promise((r) => setTimeout(r, 10));

  assert.equal(client.__metrics().activeAuthListeners, 1);
  assert.equal(getMarketplaceStoreSnapshot().hasActiveAuthListener, true);
  assert.equal(getMarketplaceStoreSnapshot().configListenerAttached, true);
  assert.ok(client.__metrics().authUnsubscribeCount >= 1);

  await act(async () => {
    root.render(React.createElement(Consumer, { label: 'two-only' }));
  });
  assert.equal(client.__metrics().activeAuthListeners, 1);
  assert.equal(getMarketplaceStoreSnapshot().configListenerAttached, true);

  await act(async () => {
    root.unmount();
  });
  assert.equal(client.__metrics().activeAuthListeners, 0);
  assert.equal(getMarketplaceStoreSnapshot().hasActiveAuthListener, false);
  assert.equal(getMarketplaceStoreSnapshot().configListenerAttached, false);
});

test('F-03 & F-06: AuthModal DOM signup freeze, 403 fail-closed refusal, and 200 bootstrap-first-admin Edge Function refresh', async () => {
  const validUrl = 'https://sarvextestproj.supabase.co';
  const validAnonKey = makeAnonJwt('anon');

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sarvex-authmodal-test-'));
  const authBundleOut = path.join(tmpDir, 'auth-modal.mjs');
  const clientBundleOut = path.join(tmpDir, 'supabase-client.mjs');
  const storeHref = pathToFileURL(path.resolve(process.cwd(), 'src/lib/marketplaceStore.ts')).href;

  try {
    await build({
      entryPoints: [path.resolve(process.cwd(), 'src/lib/supabaseClient.ts')],
      bundle: true,
      format: 'esm',
      platform: 'node',
      define: { 'import.meta.env': JSON.stringify({}) },
      outfile: clientBundleOut,
      plugins: [createNodeProjectExternalResolverPlugin()],
    });

    await build({
      entryPoints: [path.resolve(process.cwd(), 'src/components/AuthModal.tsx')],
      bundle: true,
      format: 'esm',
      platform: 'node',
      define: { 'import.meta.env': JSON.stringify({}) },
      outfile: authBundleOut,
      plugins: [
        createNodeProjectExternalResolverPlugin((args) => {
          if (args.path === '../lib/marketplaceStore') {
            return { path: storeHref, external: true };
          }
          if (args.path === '../lib/supabaseClient') {
            return { path: pathToFileURL(clientBundleOut).href, external: true };
          }
          return null;
        }),
      ],
    });

    const { AuthModal: TestAuthModal } = await import(pathToFileURL(authBundleOut).href);
    const { saveSupabaseConfig, getSupabase, clearSupabaseConfig } = await import(pathToFileURL(clientBundleOut).href);

    let rpcIsAdmin = false;
    const authClient = createMockSupabase({
      userId: ADMIN_UID,
      email: 'founder@example.test',
      isAdminRpcResult: async () => ({ data: rpcIsAdmin, error: null }),
    });

    const savedBroadcastChannel = (globalThis as any).BroadcastChannel;
    (globalThis as any).BroadcastChannel = undefined;
    try {
      const loggedOutClient = createMockSupabase({ userId: null });
      __configureMarketplaceStoreForTests({ supabaseProvider: () => loggedOutClient, resetState: true });
      const containerA = (globalThis as any).document.createElement('div');
      const rootA = createRoot(containerA);

      await act(async () => {
        rootA.render(React.createElement(TestAuthModal, { isOpen: true, onClose: () => {} }));
      });

      const toggleBtn = containerA.querySelectorAll(
        (el: any) => el.tagName === 'BUTTON' && el.textContent.includes('Create free account')
      )[0];
      assert.ok(toggleBtn, 'Sign up toggle button must render');

      await act(async () => {
        toggleBtn.click();
      });
      assert.match(containerA.textContent, /New account registration is paused|Connect Supabase before creating a new account/i);
      const submitBtn = containerA.querySelectorAll((el: any) => el.type === 'submit')[0];
      assert.ok(submitBtn);
      assert.equal(submitBtn.disabled, true);
      assert.match(submitBtn.textContent, /Registration Paused/i);

      await act(async () => {
        rootA.unmount();
      });

      __configureMarketplaceStoreForTests({ supabaseProvider: () => authClient, resetState: true });

      saveSupabaseConfig(validUrl, validAnonKey);
      await syncSupabase({ forceRestart: true });
      assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'customer');

      const fetchCalls: Array<{ url: string; method: string; authHeader: string | null }> = [];
      let nextBootstrapStatus = 403;
      let nextBootstrapBody: Record<string, unknown> = {
        success: false,
        error: 'This account is not authorized for initial administrator setup.',
      };

      (globalThis as any).fetch = async (input: RequestInfo | URL, init?: RequestInit) => {
        const reqUrl = typeof input === 'string' ? input : input instanceof URL ? input.toString() : input.url;
        const hdrs = new Headers(init?.headers || (input instanceof Request ? input.headers : undefined));
        fetchCalls.push({
          url: reqUrl,
          method: init?.method || 'GET',
          authHeader: hdrs.get('authorization'),
        });
        if (reqUrl.includes('/functions/v1/bootstrap-first-admin')) {
          return new Response(JSON.stringify(nextBootstrapBody), {
            status: nextBootstrapStatus,
            headers: { 'Content-Type': 'application/json' },
          });
        }
        return new Response(JSON.stringify({}), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        });
      };

      const containerB = (globalThis as any).document.createElement('div');
      const rootB = createRoot(containerB);
      await act(async () => {
        rootB.render(React.createElement(TestAuthModal, { isOpen: true, onClose: () => {} }));
      });

      const getVerifyBtn = () =>
        containerB.querySelectorAll(
          (el: any) => el.tagName === 'BUTTON' && el.textContent.includes('Verify Initial Admin Access')
        )[0];

      assert.ok(getVerifyBtn(), 'Verify Initial Admin Access button must render for non-admin signed-in user');

      await act(async () => {
        getVerifyBtn().click();
        await new Promise((r) => setTimeout(r, 25));
      });

      assert.equal(fetchCalls.length >= 1, true);
      assert.ok(fetchCalls.some((c) => c.url.includes('/functions/v1/bootstrap-first-admin')));
      const alertEl = containerB.querySelectorAll((el: any) => el.getAttribute('role') === 'alert')[0];
      assert.ok(alertEl, 'Failed bootstrap must render role="alert" error banner');
      assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'customer');

      rpcIsAdmin = true;
      nextBootstrapStatus = 200;
      nextBootstrapBody = {
        success: true,
        already_admin: false,
        message: 'The first SARVEX administrator seat was assigned.',
      };

      await act(async () => {
        getVerifyBtn().click();
        await new Promise((r) => setTimeout(r, 25));
      });

      assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'admin');
      assert.equal(getMarketplaceStoreSnapshot().activeRole, 'admin');
      assert.equal(getVerifyBtn(), undefined, 'Initial Admin card must disappear once admin role is verified');

      await act(async () => {
        rootB.unmount();
      });
    } finally {
      await getSupabase()?.auth?.stopAutoRefresh?.();
      clearSupabaseConfig();
      if (savedBroadcastChannel === undefined) delete (globalThis as any).BroadcastChannel;
      else (globalThis as any).BroadcastChannel = savedBroadcastChannel;
    }
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test('F-03: SIGNED_IN user-switch scrubs previous session & sarvex_pending_checkout_v1 before hydrating new user', async () => {
  const switchClient = createMockSupabase({
    userId: ADMIN_UID,
    simulateOrderRls: true,
    isAdminRpcResult: async () => ({
      data: (await switchClient.auth.getSession()).data.session?.user?.id === ADMIN_UID,
      error: null,
    }),
    ordersRows: [
      { id: ORDER_ID, order_code: 'SRX-A', customer_id: ADMIN_UID, total_amount: 500, status: 'placed' },
      { id: '66666666-6666-4666-8666-666666666699', order_code: 'SRX-B', customer_id: SELLER_UID, total_amount: 250, status: 'placed' },
    ],
  });

  __configureMarketplaceStoreForTests({ supabaseProvider: () => switchClient });
  ensureMarketplaceStoreListeners();
  await syncSupabase({ forceRestart: true });

  (globalThis as any).localStorage.setItem(
    PENDING_CHECKOUT_STORAGE_KEY,
    JSON.stringify({ fingerprint: 'user-a', key: 'key-user-a' })
  );
  const epochBeforeSwitch = getMarketplaceStoreSnapshot().sessionEpoch;
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.id, ADMIN_UID);
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.role, 'admin');
  assert.equal(getMarketplaceStoreSnapshot().orders.length, 2);

  await switchClient.__emitAuth('SIGNED_IN', SELLER_UID);

  const afterSnap = getMarketplaceStoreSnapshot();
  assert.ok(afterSnap.sessionEpoch > epochBeforeSwitch);
  assert.equal(afterSnap.currentUser?.id, SELLER_UID);
  assert.equal(afterSnap.currentUser?.role, 'customer');
  assert.equal(afterSnap.activeRole, 'customer');
  assert.equal(afterSnap.orders.length, 1);
  assert.equal(afterSnap.orders[0].id, 'SRX-B');
  assert.equal((globalThis as any).localStorage.getItem(PENDING_CHECKOUT_STORAGE_KEY), null);
});

test('F-03: handleSupabaseConfigChange clears all user state and sarvex_pending_checkout_v1', async () => {
  const clientA = createMockSupabase({
    userId: ADMIN_UID,
    isAdminRpcResult: true,
    ordersRows: [
      { id: ORDER_ID, order_code: 'SRX-1', customer_id: ADMIN_UID, total_amount: 500, status: 'placed' },
    ],
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => clientA });
  ensureMarketplaceStoreListeners();
  await syncSupabase({ forceRestart: true });

  (globalThis as any).localStorage.setItem(
    PENDING_CHECKOUT_STORAGE_KEY,
    JSON.stringify({ fingerprint: 'cfg', key: 'pending-cfg-key' })
  );
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.id, ADMIN_UID);
  assert.equal(getMarketplaceStoreSnapshot().orders.length, 1);

  __configureMarketplaceStoreForTests({ supabaseProvider: () => null });
  handleSupabaseConfigChange();
  await new Promise((r) => setTimeout(r, 10));

  const snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser, null);
  assert.equal(snap.activeRole, 'customer');
  assert.equal(snap.orders.length, 0);
  assert.equal(snap.cart.length, 0);
  assert.equal(snap.addresses.length, 0);
  assert.equal(snap.wishlistIds.length, 0);
  assert.equal((globalThis as any).localStorage.getItem(PENDING_CHECKOUT_STORAGE_KEY), null);
});

test('F-03: stale async syncSupabase, loginUserWithSupabase, and refreshCurrentUserRole responses are rejected after logout', async () => {
  const slowClient = createMockSupabase({
    userId: ADMIN_UID,
    isAdminRpcResult: true,
    getSessionDelayMs: 40,
    getUserDelayMs: 40,
    signInDelayMs: 40,
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => slowClient });

  const pendingSync = syncSupabase({ forceRestart: true });
  await new Promise((r) => setTimeout(r, 10));
  await logoutUser();
  await pendingSync;

  let snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser, null);
  assert.equal(snap.activeRole, 'customer');

  const pendingLogin = loginUserWithSupabase('admin@example.test', 'password123', false);
  await new Promise((r) => setTimeout(r, 10));
  await logoutUser();
  const loginRes = await pendingLogin;
  assert.equal(loginRes.success, false);
  assert.equal(getMarketplaceStoreSnapshot().currentUser, null);

  const pendingRoleRefresh = refreshCurrentUserRole(true);
  await new Promise((r) => setTimeout(r, 10));
  __configureMarketplaceStoreForTests({ supabaseProvider: () => null });
  handleSupabaseConfigChange();
  assert.equal(await pendingRoleRefresh, false);
  assert.equal(getMarketplaceStoreSnapshot().currentUser, null);
  assert.equal(getMarketplaceStoreSnapshot().activeRole, 'customer');
});

test('F-03: mid-flight write mutation aborts fail-closed without local state mutation when session epoch changes post-await', async () => {
  const { mod: testStore, cleanup } = await buildEnabledTestStoreBundle('sarvex-epoch-test-');

  try {
    const delayClient = createMockSupabase({
      userId: CUSTOMER_UID,
      runtimeWritesEnabled: true,
      profileUpdateDelayMs: 45,
      cartUpsertDelayMs: 45,
      placeOrderDelayMs: 45,
      productsRows: [
        {
          id: PRODUCT_ID,
          seller_shop_id: SHOP_ID,
          product_name: 'Test Item',
          category: 'mobiles',
          price_inr: 500,
          mrp: 700,
          stock_quantity: 5,
          is_archived: false,
        },
      ],
    });

    testStore.__configureMarketplaceStoreForTests({ supabaseProvider: () => delayClient, resetState: true });
    await testStore.syncSupabase({ forceRestart: true });
    assert.equal(testStore.getMarketplaceStoreSnapshot().marketplaceWritesEnabled, true);

    const profileCheck = assert.rejects(
      testStore.updateCustomerProfile({ fullName: 'Hijacked', phone: '9000000000' }),
      /session changed|signed out/i
    );
    await new Promise((r) => setTimeout(r, 10));
    await testStore.logoutUser();
    await profileCheck;
    assert.equal(testStore.getMarketplaceStoreSnapshot().currentUser, null);

    await testStore.syncSupabase({ forceRestart: true });
    const prod = testStore.getMarketplaceStoreSnapshot().products[0];
    assert.ok(prod);
    const cartCheck = assert.rejects(
      testStore.addToCart(prod, 2),
      /session changed|signed out/i
    );
    await new Promise((r) => setTimeout(r, 10));
    await testStore.logoutUser();
    await cartCheck;
    assert.equal(testStore.getMarketplaceStoreSnapshot().cart.length, 0);

    await testStore.syncSupabase({ forceRestart: true });
    await testStore.addToCart(prod, 1);
    assert.equal(testStore.getMarketplaceStoreSnapshot().cart.length, 1);
    const orderCheck = assert.rejects(
      testStore.placeOrder({
        customerName: 'User',
        customerPhone: '9876543210',
        shippingAddress: '10 MG Road, Pune',
        city: 'Pune',
        state: 'Maharashtra',
        pincode: '411001',
      }),
      /session changed|signed out/i
    );
    await new Promise((r) => setTimeout(r, 10));
    testStore.__configureMarketplaceStoreForTests({ supabaseProvider: () => null });
    testStore.handleSupabaseConfigChange();
    await orderCheck;
    assert.equal(testStore.getMarketplaceStoreSnapshot().orders.length, 0);
    assert.equal((globalThis as any).localStorage.getItem(testStore.PENDING_CHECKOUT_STORAGE_KEY), null);
  } finally {
    cleanup();
  }
});

test('F-03: logout and SIGNED_OUT clear all user-specific state and sarvex_pending_checkout_v1', async () => {
  const adminClient = createMockSupabase({
    userId: ADMIN_UID,
    isAdminRpcResult: true,
    ordersRows: [
      { id: ORDER_ID, order_code: 'SRX-1', customer_id: ADMIN_UID, total_amount: 500, status: 'placed' },
    ],
  });
  __configureMarketplaceStoreForTests({ supabaseProvider: () => adminClient });
  ensureMarketplaceStoreListeners();
  await syncSupabase({ forceRestart: true });

  (globalThis as any).localStorage.setItem(
    PENDING_CHECKOUT_STORAGE_KEY,
    JSON.stringify({ fingerprint: 'test', key: 'pending-idemp-key' })
  );
  assert.equal(getMarketplaceStoreSnapshot().currentUser?.id, ADMIN_UID);
  assert.equal(getMarketplaceStoreSnapshot().orders.length, 1);

  await logoutUser();
  let snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser, null);
  assert.equal(snap.activeRole, 'customer');
  assert.equal(snap.orders.length, 0);
  assert.equal(snap.cart.length, 0);
  assert.equal(snap.addresses.length, 0);
  assert.equal(snap.wishlistIds.length, 0);
  assert.equal((globalThis as any).localStorage.getItem(PENDING_CHECKOUT_STORAGE_KEY), null);

  await syncSupabase({ forceRestart: true });
  (globalThis as any).localStorage.setItem(
    PENDING_CHECKOUT_STORAGE_KEY,
    JSON.stringify({ fingerprint: 'test2', key: 'pending-idemp-key-2' })
  );
  await adminClient.__emitAuth('SIGNED_OUT', null);

  snap = getMarketplaceStoreSnapshot();
  assert.equal(snap.currentUser, null);
  assert.equal(snap.orders.length, 0);
  assert.equal((globalThis as any).localStorage.getItem(PENDING_CHECKOUT_STORAGE_KEY), null);
});

test('COD placeOrder validation, retry-safe in-memory idempotency, and zero PII in localStorage', async () => {
  const { mod: testStore, cleanup } = await buildEnabledTestStoreBundle('sarvex-cod-checkout-test-');

  try {
    const seenIdempotencyKeys: string[] = [];
    let attempt = 0;

    const checkoutClient = createMockSupabase({
      userId: CUSTOMER_UID,
      runtimeWritesEnabled: true,
      sellerShopsRows: [
        { id: SHOP_ID, owner_id: SELLER_UID, shop_name: 'Active Shop', approval_status: 'approved', is_archived: false },
      ],
      productsRows: [
        {
          id: PRODUCT_ID,
          seller_shop_id: SHOP_ID,
          product_name: 'Handloom Kurta',
          category: 'fashion',
          price_inr: 500,
          mrp: 750,
          stock_quantity: 5,
          is_archived: false,
        },
      ],
      placeOrderRpcHandler: async (params) => {
        attempt += 1;
        seenIdempotencyKeys.push(String(params.p_idempotency_key || ''));
        if (attempt === 1) {
          return { data: null, error: { message: 'Temporary RPC timeout' } };
        }
        return {
          data: {
            success: true,
            order_id: ORDER_ID,
            order_code: 'SRX-2026-COD1',
            total_amount: 500,
            active_total_amount: 500,
            cancelled_amount: 0,
            status: 'placed',
          },
          error: null,
        };
      },
    });

    testStore.__configureMarketplaceStoreForTests({ supabaseProvider: () => checkoutClient, resetState: true });
    await testStore.syncSupabase({ forceRestart: true });
    const prod = testStore.getMarketplaceStoreSnapshot().products[0];
    assert.ok(prod);
    await testStore.addToCart(prod, 1);

    await assert.rejects(
      testStore.placeOrder({
        customerName: 'Aarav Sharma',
        customerPhone: '12345',
        shippingAddress: '10 MG Road, Pune',
        city: 'Pune',
        state: 'Maharashtra',
        pincode: '411001',
      }),
      /10-digit Indian mobile number/i
    );

    await assert.rejects(
      testStore.placeOrder({
        customerName: 'Aarav Sharma',
        customerPhone: '9876543210',
        shippingAddress: '10',
        city: 'Pune',
        state: 'Maharashtra',
        pincode: '411001',
      }),
      /between 5 and 300 characters/i
    );

    await assert.rejects(
      testStore.placeOrder({
        customerName: 'Aarav Sharma',
        customerPhone: '9876543210',
        shippingAddress: '10 MG Road, Pune',
        city: 'Pune',
        state: 'Maharashtra',
        pincode: '011001',
      }),
      /6-digit Indian PIN code/i
    );

    await assert.rejects(
      testStore.placeOrder({
        customerName: 'Aarav Sharma',
        customerPhone: '9876543210',
        customerEmail: 'not-an-email',
        shippingAddress: '10 MG Road, Pune',
        city: 'Pune',
        state: 'Maharashtra',
        pincode: '411001',
      }),
      /valid email address/i
    );

    const validOrderInput = {
      customerName: 'Aarav Sharma',
      customerPhone: '9876543210',
      customerEmail: 'aarav@example.test',
      shippingAddress: '22 Residency Road, Ashok Nagar',
      city: 'Bengaluru',
      state: 'Karnataka',
      pincode: '560025',
    };

    // First attempt fails at RPC -> idempotency key preserved ONLY in memory, zero PII written to localStorage
    await assert.rejects(testStore.placeOrder(validOrderInput), /Temporary RPC timeout/i);
    assert.equal(testStore.getMarketplaceStoreSnapshot().inMemoryIdempotencyCount, 1);
    assert.equal((globalThis as any).localStorage.length, 0);
    assert.equal((globalThis as any).localStorage.getItem(testStore.PENDING_CHECKOUT_STORAGE_KEY), null);

    // Identical retry reuses same in-memory idempotency key and clears it cleanly upon success
    const created = await testStore.placeOrder(validOrderInput);
    assert.equal(created.id, 'SRX-2026-COD1');
    assert.equal(created.databaseId, ORDER_ID);
    assert.equal(created.totalAmount, 500);
    assert.equal(created.status, 'placed');
    assert.equal(seenIdempotencyKeys.length, 2);
    assert.equal(seenIdempotencyKeys[0], seenIdempotencyKeys[1]);
    assert.equal(testStore.getMarketplaceStoreSnapshot().inMemoryIdempotencyCount, 0);
    assert.equal((globalThis as any).localStorage.length, 0);
  } finally {
    cleanup();
  }
});

test('Archived seller shop & ownership guards fail closed on addProduct, updateProduct, archiveProduct, and archiveSellerShop', async () => {
  const { mod: testStore, cleanup } = await buildEnabledTestStoreBundle('sarvex-archive-guards-test-');

  try {
    const sellerClient = createMockSupabase({
      userId: SELLER_UID,
      runtimeWritesEnabled: true,
      sellerShopsRows: [
        { id: SHOP_ID, owner_id: SELLER_UID, shop_name: 'Archived Store', approval_status: 'approved', is_archived: true },
      ],
      productsRows: [
        {
          id: PRODUCT_ID,
          seller_shop_id: SHOP_ID,
          product_name: 'Old Listing',
          category: 'mobiles',
          price_inr: 500,
          mrp: 600,
          stock_quantity: 2,
          is_archived: false,
        },
      ],
    });

    testStore.__configureMarketplaceStoreForTests({ supabaseProvider: () => sellerClient, resetState: true });
    await testStore.syncSupabase({ forceRestart: true });

    await assert.rejects(
      testStore.addProduct({
        sellerId: SHOP_ID,
        sellerName: 'Archived Store',
        title: 'Blocked Item',
        description: 'Should fail closed',
        category: 'mobiles',
        price: 100,
        mrp: 150,
        stock: 2,
        imageUrl: '',
        isCodAvailable: true,
      }),
      /Archived seller shops/i
    );

    await assert.rejects(
      testStore.updateProduct(PRODUCT_ID, {
        title: 'Modified',
        description: 'Desc',
        category: 'mobiles',
        price: 100,
        mrp: 150,
        stock: 2,
        imageUrl: '',
      }),
      /Archived seller shops/i
    );

    await assert.rejects(testStore.archiveProduct(PRODUCT_ID, true), /Archived seller shops/i);

    const otherBuyerClient = createMockSupabase({
      userId: CUSTOMER_UID,
      runtimeWritesEnabled: true,
      sellerShopsRows: [
        { id: SHOP_ID, owner_id: SELLER_UID, shop_name: 'Archived Store', approval_status: 'approved', is_archived: true },
      ],
    });
    testStore.__configureMarketplaceStoreForTests({ supabaseProvider: () => otherBuyerClient, resetState: true });
    await testStore.syncSupabase({ forceRestart: true });

    await assert.rejects(testStore.archiveSellerShop(SHOP_ID, false), /owning merchant or an administrator/i);
  } finally {
    cleanup();
  }
});

test('F-03 & F-06: zero browser alert() calls remain and MARKETPLACE_WRITES_ENABLED stays false in hardened source', () => {
  const storeSource = fs.readFileSync(path.join(process.cwd(), 'src/lib/marketplaceStore.ts'), 'utf8');
  const authModalSource = fs.readFileSync(path.join(process.cwd(), 'src/components/AuthModal.tsx'), 'utf8');

  assert.equal(/\balert\s*\(/.test(storeSource), false, 'marketplaceStore.ts must contain zero alert() calls');
  assert.equal(/\balert\s*\(/.test(authModalSource), false, 'AuthModal.tsx must contain zero alert() calls');
  assert.match(storeSource, /export const MARKETPLACE_WRITES_ENABLED = false;/);
  assert.match(authModalSource, /supabase\.functions\.invoke\(\s*['"]bootstrap-first-admin['"]/);
  assert.match(authModalSource, /refreshCurrentUserRole\(\s*true\s*\)/);
  assert.match(authModalSource, /isSignUp && !marketplaceWritesEnabled/);
});
