import ITable from './ITable';
import rdb from '@ohos.data.relationalStore';
import { common } from '@kit.AbilityKit';
import { createLogger } from '../Logger';

export type ValueType = number | string | boolean | Uint8Array;

export type ValuesBucket = {
  [key: string]: ValueType | Uint8Array | null;
};

const logger = createLogger('AbsTable');

/**
 * 数据库表抽象类，实现 ITable 接口，
 * 封装常用的增、删、改、查操作（全链路异常日志 + ResultSet 句柄安全释放）
 */
export default abstract class AbsTable<T> implements ITable {
  protected readonly tableName: string;
  private readonly dbName: string;
  protected futureDb: Promise<rdb.RdbStore>;

  constructor(dbName: string, tableName: string, context: common.Context) {
    if (!dbName.toLowerCase().endsWith('.db')) {
      dbName = dbName + '.db';
      logger.debug(`Auto append .db suffix: ${dbName}`);
    }
    this.dbName = dbName;
    this.tableName = tableName;
    this.futureDb = this.initDb(context);
  }

  /** 获取并初始化数据库 */
  private async initDb(context: common.Context): Promise<rdb.RdbStore> {
    logger.debug('initDb dbName=' + this.dbName + ' tableName=' + this.tableName);
    let db: rdb.RdbStore;
    try {
      db = await rdb.getRdbStore(context, {
        name: this.dbName,
        securityLevel: rdb.SecurityLevel.S1
      });
    } catch (e) {
      logger.error(`getRdbStore failed: ${JSON.stringify(e)}`);
      throw e;
    }
    await this.init(db);
    return db;
  }

  /** 初始化数据库表 */
  protected async init(db: rdb.RdbStore): Promise<void> {
    try {
      return await db.executeSql(this.getCreateTableSql());
    } catch (e) {
      logger.error(`init executeSql failed: ${JSON.stringify(e)}`);
      throw e;
    }
  }

  getTableName(): string {
    return this.tableName;
  }

  getPredicates() {
    return new rdb.RdbPredicates(this.tableName);
  }

  abstract getColumnId(): string;

  abstract getTableColumns(): string[];

  abstract getCreateTableSql(): string;

  bindToValuesBucket(bucket: ValuesBucket, item: T) {
    this.getTableColumns().forEach((col) => {
      bucket[col] = item[col];
    });
  }

  abstract createItem(cursor: rdb.ResultSet): T;

  abstract getEntityId(item: T): ValueType;

  /** 清空表（异常向上抛出，调用方可感知失败） */
  async clearTable(): Promise<void> {
    const db = await this.futureDb;
    try {
      db.beginTransaction();
      await db.executeSql("delete from " + this.tableName);
      try {
        await db.executeSql("update sqlite_sequence SET seq = 0 where name = ?", [this.tableName]);
      } catch (_seqErr) {
        // 非自增表可能没有 sqlite_sequence 记录，忽略该子步骤错误
      }
      db.commit();
    } catch (e) {
      logger.error(`clearTable failed: ${e instanceof Error ? e.message : String(e)}`);
      try {
        db.rollBack();
      } catch (rollError) {
        logger.error(`rollBack failed: ${rollError instanceof Error ? rollError.message : String(rollError)}`);
      }
      throw e;
    }
  }

  /** 插入数据 */
  async insert(item: T): Promise<number> {
    const bucket: ValuesBucket = {};
    this.bindToValuesBucket(bucket, item);
    const db = await this.futureDb;
    try {
      return await db.insert(this.tableName, bucket);
    } catch (e) {
      logger.error(`insert failed: ${JSON.stringify(e)}`);
      throw e;
    }
  }

  /** 删除单条数据 */
  async delete(item: T): Promise<number> {
    const predicates = this.getPredicates()
      .equalTo(this.getColumnId(), this.getEntityId(item));
    return this.deleteItem(predicates);
  }

  async deleteItems(...items: T[]): Promise<number[]> {
    if (!items) {
      return [];
    }
    const results: number[] = [];
    for (const item of items) {
      const predicates = this.getPredicates()
        .equalTo(this.getColumnId(), this.getEntityId(item));
      results.push(await this.deleteItem(predicates));
    }
    return results;
  }

  /** 按条件删除数据 */
  async deleteItem(predicates: rdb.RdbPredicates): Promise<number> {
    const db = await this.futureDb;
    try {
      return await db.delete(predicates);
    } catch (e) {
      logger.error(`delete failed: ${JSON.stringify(e)}`);
      throw e;
    }
  }

  /** 更新数据 */
  async update(item: T, predicates?: rdb.RdbPredicates): Promise<number> {
    const bucket: ValuesBucket = {};
    this.bindToValuesBucket(bucket, item);
    bucket[this.getColumnId()] = undefined;
    const db = await this.futureDb;
    if (!predicates) {
      predicates = this.getPredicates().equalTo(this.getColumnId(), this.getEntityId(item));
    }
    try {
      return await db.update(bucket, predicates);
    } catch (e) {
      logger.error(`update failed: ${JSON.stringify(e)}`);
      throw e;
    }
  }

  /** 查询所有数据 */
  async queryAll(predicates?: rdb.RdbPredicates): Promise<T[]> {
    if (!predicates) {
      predicates = this.getPredicates();
    }
    return this.query(predicates, this.getTableColumns());
  }

  /** 按条件查询数据（finally 保证关闭 ResultSet，防止句柄泄漏） */
  async query(predicates: rdb.RdbPredicates, columns?: Array<string>): Promise<T[]> {
    const db = await this.futureDb;
    let resultSet: rdb.ResultSet;
    try {
      resultSet = await db.query(predicates, columns);
    } catch (e) {
      logger.error(`query failed: ${JSON.stringify(e)}`);
      throw e;
    }
    const items: T[] = [];
    try {
      if (resultSet.goToFirstRow()) {
        do {
          items.push(this.createItem(resultSet));
        } while (resultSet.goToNextRow());
      }
    } catch (e) {
      logger.error(`traverse resultSet failed: ${JSON.stringify(e)}`);
      throw e;
    } finally {
      try {
        resultSet.close();
      } catch (closeErr) {
        logger.warn(`resultSet.close failed: ${JSON.stringify(closeErr)}`);
      }
    }
    return items;
  }
}
